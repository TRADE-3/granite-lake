-- One account (users row) can hold many wallets, one per device. Each wallet
-- has its own on-chain UserCap. users.user_wallet stays as the first one.
create table if not exists user_wallets (
  user_wallet text primary key,
  user_id text not null references users(user_id) on delete cascade,
  user_cap_id text not null,
  add_user_tx_digest text not null,
  created_at timestamptz not null default now()
);

create index if not exists user_wallets_user_idx on user_wallets(user_id);

insert into user_wallets (user_wallet, user_id, user_cap_id, add_user_tx_digest, created_at)
select user_wallet, user_id, user_cap_id, add_user_tx_digest, created_at from users
on conflict (user_wallet) do nothing;

-- A session belongs to the wallet that signed in.
alter table auth_refresh_tokens add column if not exists user_wallet text;

update auth_refresh_tokens t
set user_wallet = u.user_wallet
from users u
where u.user_id = t.user_id and t.user_wallet is null;
