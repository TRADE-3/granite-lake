-- One-off: an account self-deleted before 012 was only marked disabled, which
-- blocks registering again. Remove it the way DELETE /auth/account now does.
-- Its wallets are already disabled on chain. Does nothing on a stack where this
-- account does not exist or is not disabled.

create temp table releasing on commit drop as
select user_id, user_email, user_wallet, 'deleted:' || gen_random_uuid() as anonymous_user_id
from users
where lower(user_email) = 'joshua.brionne@gmail.com' and status = 'disabled';

create temp table releasing_wallets on commit drop as
select user_wallet from releasing
union
select w.user_wallet from user_wallets w join releasing r on r.user_id = w.user_id;

insert into deleted_wallets (user_wallet)
select user_wallet from releasing_wallets
on conflict do nothing;

-- Spend caps are computed from this ledger, so its rows are kept.
update sponsor_transactions s
set user_id = r.anonymous_user_id
from releasing r
where s.user_id = r.user_id;

delete from otp_sessions o
using releasing r
where o.user_id = r.user_id or o.user_email = r.user_email;

delete from auth_challenges where user_wallet in (select user_wallet from releasing_wallets);

-- Cascades to user_wallets and auth_refresh_tokens.
delete from users where user_id in (select user_id from releasing);
