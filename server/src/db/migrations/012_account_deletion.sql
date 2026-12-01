-- Self-service account deletion (DELETE /auth/account).

-- Wallets disabled on chain by their owner's deletion, so that registering one
-- again can re-enable it. Holds no email or profile data.
create table if not exists deleted_wallets (
  user_wallet text primary key,
  deleted_at timestamptz not null default now()
);

-- Spend caps are computed from this ledger, so its rows outlive the account
-- under an anonymous user_id.
alter table sponsor_transactions drop constraint if exists sponsor_transactions_user_id_fkey;
