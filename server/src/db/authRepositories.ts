import { pool } from "./pool.js";

export type Queryable = Pick<typeof pool, "query">;

export type AuthUserRow = {
  userId: string;
  userEmail: string;
  userWallet: string;
  status: "active" | "disabled";
  userCapId: string;
  addUserTxDigest: string;
  registryDomain: string | null;
  // bigint: pg returns it as a string; compare numerically.
  trade3UserId: string | null;
  // Set when this account already holds the wallet being signed in.
  walletCapId?: string | null;
  walletTxDigest?: string | null;
};

const AUTH_USER_COLUMNS = `
  user_id as "userId",
  user_email as "userEmail",
  user_wallet as "userWallet",
  status,
  user_cap_id as "userCapId",
  add_user_tx_digest as "addUserTxDigest",
  registry_domain as "registryDomain",
  trade3_user_id as "trade3UserId"
`;

/**
 * Runs fn while holding Postgres advisory locks on every key, so two exchanges
 * for the same Trade3 user or wallet cannot both call add_user. fn must use the
 * connection it is given: taking another from the pool while holding this one
 * could exhaust it.
 */
export async function withAdvisoryLocks<T>(keys: string[], fn: (db: Queryable) => Promise<T>): Promise<T> {
  const client = await pool.connect();

  try {
    // Sorted, so two callers can never wait on each other.
    for (const key of [...keys].sort()) {
      await client.query(`select pg_advisory_lock(hashtextextended($1, 0))`, [key]);
    }
    return await fn(client);
  } finally {
    try {
      await client.query(`select pg_advisory_unlock_all()`);
      client.release();
    } catch {
      // A connection that cannot unlock must not go back into the pool.
      client.release(true);
    }
  }
}

export async function findExchangeCandidates(
  db: Queryable,
  input: { trade3UserId: number; userWallet: string; userEmail: string }
): Promise<AuthUserRow[]> {
  const result = await db.query<AuthUserRow>(
    `
      select ${AUTH_USER_COLUMNS}, wallet_cap_id as "walletCapId", wallet_tx_digest as "walletTxDigest"
      from users
      -- Renamed so they do not clash with the users columns of the same name.
      left join (
        select user_id as wallet_user_id, user_cap_id as wallet_cap_id, add_user_tx_digest as wallet_tx_digest
        from user_wallets
        where user_wallet = $2
      ) w on w.wallet_user_id = users.user_id
      where trade3_user_id = $1 or user_email = $3 or w.wallet_user_id is not null
    `,
    [input.trade3UserId, input.userWallet, input.userEmail]
  );

  return result.rows;
}

export async function insertUserWallet(
  db: Queryable,
  input: { userId: string; userWallet: string; userCapId: string; addUserTxDigest: string }
): Promise<void> {
  await db.query(
    `
      insert into user_wallets (user_wallet, user_id, user_cap_id, add_user_tx_digest)
      values ($1, $2, $3, $4)
    `,
    [input.userWallet, input.userId, input.userCapId, input.addUserTxDigest]
  );
}

/** Every wallet of an account, oldest first. */
export async function listUserWallets(userId: string, db: Queryable = pool): Promise<string[]> {
  const result = await db.query<{ userWallet: string }>(
    `select user_wallet as "userWallet" from user_wallets where user_id = $1 order by created_at, user_wallet`,
    [userId]
  );

  return result.rows.map((row) => row.userWallet);
}

export async function findAccount(
  db: Queryable,
  userId: string
): Promise<(AuthUserRow & { userWallet: string }) | null> {
  const result = await db.query<AuthUserRow>(`select ${AUTH_USER_COLUMNS} from users where user_id = $1`, [userId]);

  return result.rows[0] ?? null;
}

export async function isDeletedWallet(userWallet: string, db: Queryable = pool): Promise<boolean> {
  const result = await db.query(`select 1 from deleted_wallets where user_wallet = $1`, [userWallet]);

  return Boolean(result.rowCount);
}

export async function forgetDeletedWallet(db: Queryable, userWallet: string): Promise<void> {
  await db.query(`delete from deleted_wallets where user_wallet = $1`, [userWallet]);
}

/**
 * Removes everything held about an account, all or nothing. db must be a single
 * connection, such as the one withAdvisoryLocks provides.
 */
export async function deleteAccountData(
  db: Queryable,
  input: { userId: string; userEmail: string; wallets: string[]; anonymousUserId: string }
): Promise<void> {
  await db.query("begin");

  try {
    await db.query(`insert into deleted_wallets (user_wallet) select unnest($1::text[]) on conflict do nothing`, [
      input.wallets,
    ]);
    await db.query(`update sponsor_transactions set user_id = $2 where user_id = $1`, [
      input.userId,
      input.anonymousUserId,
    ]);
    await db.query(`delete from otp_sessions where user_id = $1 or user_email = $2`, [input.userId, input.userEmail]);
    await db.query(`delete from auth_challenges where user_wallet = any($1::text[])`, [input.wallets]);
    // Cascades to user_wallets and auth_refresh_tokens.
    await db.query(`delete from users where user_id = $1`, [input.userId]);
    await db.query("commit");
  } catch (error) {
    await db.query("rollback");
    throw error;
  }
}

export async function linkTrade3User(
  db: Queryable,
  input: { userId: string; trade3UserId: number; trade3CompanyId: number; registryDomain: string }
): Promise<void> {
  await db.query(
    `
      update users
      set
        trade3_user_id = $2,
        trade3_company_id = $3,
        registry_domain = coalesce(registry_domain, $4),
        updated_at = now()
      where user_id = $1
    `,
    [input.userId, input.trade3UserId, input.trade3CompanyId, input.registryDomain]
  );
}

export async function insertTrade3User(
  db: Queryable,
  input: {
    userId: string;
    userEmail: string;
    userWallet: string;
    userCapId: string;
    addUserTxDigest: string;
    registryDomain: string;
    trade3UserId: number;
    trade3CompanyId: number;
  }
): Promise<void> {
  await db.query(
    `
      with account as (
        insert into users (
          user_id, user_email, user_wallet, status, user_cap_id, add_user_tx_digest,
          last_verified_at, registry_domain, trade3_user_id, trade3_company_id
        )
        values ($1, $2, $3, 'active', $4, $5, now(), $6, $7, $8)
        returning user_id
      )
      insert into user_wallets (user_wallet, user_id, user_cap_id, add_user_tx_digest)
      select $3, user_id, $4, $5 from account
    `,
    [
      input.userId,
      input.userEmail,
      input.userWallet,
      input.userCapId,
      input.addUserTxDigest,
      input.registryDomain,
      input.trade3UserId,
      input.trade3CompanyId,
    ]
  );
}

export async function insertChallenge(input: {
  nonceHash: string;
  userWallet: string;
  expiresAt: Date;
}): Promise<void> {
  await pool.query(`delete from auth_challenges where expires_at < now()`);
  await pool.query(`insert into auth_challenges (nonce_hash, user_wallet, expires_at) values ($1, $2, $3)`, [
    input.nonceHash,
    input.userWallet,
    input.expiresAt.toISOString(),
  ]);
}

/** Marks a live challenge used. False if it is unknown, expired or already used. */
export async function consumeChallenge(nonceHash: string, userWallet: string): Promise<boolean> {
  const result = await pool.query(
    `
      update auth_challenges
      set used_at = now()
      where nonce_hash = $1 and user_wallet = $2 and used_at is null and expires_at > now()
    `,
    [nonceHash, userWallet]
  );

  return Boolean(result.rowCount);
}

export async function insertRefreshToken(input: {
  tokenHash: string;
  userId: string;
  userWallet: string;
  familyId: string;
  expiresAt: Date;
}): Promise<void> {
  await pool.query(
    `insert into auth_refresh_tokens (token_hash, user_id, family_id, expires_at, user_wallet)
     values ($1, $2, $3, $4, $5)`,
    [input.tokenHash, input.userId, input.familyId, input.expiresAt.toISOString(), input.userWallet]
  );
}

export type RefreshTokenRow = {
  userId: string;
  familyId: string;
  expiresAt: string | Date;
  usedAt: string | Date;
};

/** Atomically records a use; usedAt is the time of the FIRST use. */
export async function useRefreshToken(tokenHash: string): Promise<RefreshTokenRow | null> {
  const result = await pool.query<RefreshTokenRow>(
    `
      update auth_refresh_tokens
      set used_at = coalesce(used_at, now())
      where token_hash = $1
      returning user_id as "userId", family_id as "familyId", expires_at as "expiresAt", used_at as "usedAt"
    `,
    [tokenHash]
  );

  return result.rows[0] ?? null;
}

export async function revokeFamily(familyId: string): Promise<void> {
  await pool.query(`update auth_refresh_tokens set revoked_at = now() where family_id = $1 and revoked_at is null`, [
    familyId,
  ]);
}

export async function revokeFamilyOfToken(tokenHash: string): Promise<void> {
  await pool.query(
    `
      update auth_refresh_tokens
      set revoked_at = now()
      where family_id = (select family_id from auth_refresh_tokens where token_hash = $1)
        and revoked_at is null
    `,
    [tokenHash]
  );
}

/**
 * The state every token check needs. A family counts as revoked if any of its
 * tokens is, which also covers a token issued while a logout was in flight.
 */
export async function findSessionState(
  userId: string,
  familyId: string
): Promise<{ status: "active" | "disabled"; userWallet: string; revoked: boolean } | null> {
  const result = await pool.query<{ status: "active" | "disabled"; userWallet: string; revoked: boolean }>(
    `
      select
        u.status,
        coalesce(max(t.user_wallet), u.user_wallet) as "userWallet",
        bool_or(t.revoked_at is not null) as revoked
      from users u
      join auth_refresh_tokens t on t.user_id = u.user_id
      where u.user_id = $1 and t.family_id = $2
      group by u.user_id
    `,
    [userId, familyId]
  );

  return result.rows[0] ?? null;
}
