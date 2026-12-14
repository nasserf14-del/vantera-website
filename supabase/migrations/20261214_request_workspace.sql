-- VANTERA request workspace schema
-- Applied to project sxjeelaxolfeciwltbow on 2026-12-14.
alter table public.requests add column if not exists access_token_hash text;
create table if not exists public.request_messages (
 id uuid primary key default gen_random_uuid(), request_id uuid not null references public.requests(id) on delete cascade,
 sender_role text not null check (sender_role in ('admin','customer')), body text not null check (length(trim(body)) between 1 and 10000), created_at timestamptz not null default now()
);
create index if not exists request_messages_request_created_idx on public.request_messages(request_id,created_at);
create table if not exists public.request_files (
 id uuid primary key default gen_random_uuid(), request_id uuid not null references public.requests(id) on delete cascade,
 message_id uuid references public.request_messages(id) on delete set null, storage_path text not null, file_name text not null,
 mime_type text, file_size bigint, customer_url text, file_kind text not null default 'attachment' check (file_kind in ('sample','invoice','quotation','inspection','shipping','attachment')),
 created_at timestamptz not null default now(), uploaded_by uuid references auth.users(id)
);
create index if not exists request_files_request_created_idx on public.request_files(request_id,created_at);
create table if not exists public.request_quotes (
 id uuid primary key default gen_random_uuid(), request_id uuid not null references public.requests(id) on delete cascade,
 supplier_name text not null, supplier_url text, product_description text, unit_price numeric(14,2), currency text not null default 'CNY',
 moq text, lead_time text, shipping_cost numeric(14,2), notes text, created_at timestamptz not null default now()
);
create index if not exists request_quotes_request_created_idx on public.request_quotes(request_id,created_at);
create table if not exists public.request_events (
 id uuid primary key default gen_random_uuid(), request_id uuid not null references public.requests(id) on delete cascade,
 event_type text not null default 'update', status text, note text, created_at timestamptz not null default now(), created_by uuid references auth.users(id)
);
create index if not exists request_events_request_created_idx on public.request_events(request_id,created_at);
alter table public.request_messages enable row level security;
alter table public.request_files enable row level security;
alter table public.request_quotes enable row level security;
alter table public.request_events enable row level security;
create policy "admins manage request messages" on public.request_messages for all to authenticated
 using (exists(select 1 from public.vantera_admins a where a.user_id=(select auth.uid())))
 with check (exists(select 1 from public.vantera_admins a where a.user_id=(select auth.uid())));
create policy "admins manage request files" on public.request_files for all to authenticated
 using (exists(select 1 from public.vantera_admins a where a.user_id=(select auth.uid())))
 with check (exists(select 1 from public.vantera_admins a where a.user_id=(select auth.uid())));
create policy "admins manage request quotes" on public.request_quotes for all to authenticated
 using (exists(select 1 from public.vantera_admins a where a.user_id=(select auth.uid())))
 with check (exists(select 1 from public.vantera_admins a where a.user_id=(select auth.uid())));
create policy "admins manage request events" on public.request_events for all to authenticated
 using (exists(select 1 from public.vantera_admins a where a.user_id=(select auth.uid())))
 with check (exists(select 1 from public.vantera_admins a where a.user_id=(select auth.uid())));
create or replace function public.create_customer_request(p_payload jsonb,p_token text)
returns uuid language plpgsql security definer set search_path=public,extensions as $$
declare rid uuid;
begin
 if p_token is null or length(p_token)<32 then raise exception 'Invalid access token'; end if;
 if coalesce(trim(p_payload->>'customer'),'')='' or coalesce(trim(p_payload->>'phone'),'')='' or coalesce(trim(p_payload->>'product'),'')='' or coalesce(trim(p_payload->>'quantity'),'')='' or coalesce(trim(p_payload->>'destination'),'')='' then raise exception 'Missing required fields'; end if;
 insert into public.requests(category,product,quantity,quality,destination,customer,phone,notes,status,access_token_hash)
 values(coalesce(p_payload->>'category','General'),p_payload->>'product',p_payload->>'quantity',p_payload->>'quality',p_payload->>'destination',p_payload->>'customer',p_payload->>'phone',coalesce(p_payload->>'notes',''),'طلب جديد',encode(extensions.digest(p_token,'sha256'),'hex')) returning id into rid;
 insert into public.request_events(request_id,event_type,status,note) values(rid,'created','طلب جديد','تم استلام الطلب');
 return rid;
end; $$;
create or replace function public.get_customer_request(p_token text)
returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare r public.requests%rowtype;
begin
 if p_token is null or length(p_token)<32 then return null; end if;
 select * into r from public.requests where access_token_hash=encode(extensions.digest(p_token,'sha256'),'hex') limit 1;
 if not found then return null; end if;
 return jsonb_build_object(
 'request',jsonb_build_object('id',r.id,'created_at',r.created_at,'category',r.category,'product',r.product,'quantity',r.quantity,'quality',r.quality,'destination',r.destination,'status',r.status,'notes',r.notes),
 'messages',coalesce((select jsonb_agg(jsonb_build_object('id',m.id,'sender_role',m.sender_role,'body',m.body,'created_at',m.created_at) order by m.created_at) from public.request_messages m where m.request_id=r.id),'[]'::jsonb),
 'quotes',coalesce((select jsonb_agg(jsonb_build_object('id',q.id,'supplier_name',q.supplier_name,'supplier_url',q.supplier_url,'product_description',q.product_description,'unit_price',q.unit_price,'currency',q.currency,'moq',q.moq,'lead_time',q.lead_time,'shipping_cost',q.shipping_cost,'notes',q.notes,'created_at',q.created_at) order by q.created_at) from public.request_quotes q where q.request_id=r.id),'[]'::jsonb),
 'files',coalesce((select jsonb_agg(jsonb_build_object('id',f.id,'file_name',f.file_name,'file_kind',f.file_kind,'customer_url',f.customer_url,'created_at',f.created_at) order by f.created_at desc) from public.request_files f where f.request_id=r.id and f.customer_url is not null),'[]'::jsonb),'events',coalesce((select jsonb_agg(jsonb_build_object('id',e.id,'event_type',e.event_type,'status',e.status,'note',e.note,'created_at',e.created_at) order by e.created_at) from public.request_events e where e.request_id=r.id),'[]'::jsonb));
end; $$;
create or replace function public.send_customer_request_message(p_token text,p_body text)
returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare rid uuid; mid uuid;
begin
 if p_token is null or length(p_token)<32 or p_body is null or length(trim(p_body)) not between 1 and 10000 then raise exception 'Invalid request'; end if;
 select id into rid from public.requests where access_token_hash=encode(extensions.digest(p_token,'sha256'),'hex') limit 1;
 if rid is null then raise exception 'Invalid request access'; end if;
 insert into public.request_messages(request_id,sender_role,body) values(rid,'customer',trim(p_body)) returning id into mid;
 return jsonb_build_object('id',mid,'created_at',now());
end; $$;
revoke all on function public.create_customer_request(jsonb,text) from public;
grant execute on function public.create_customer_request(jsonb,text) to anon,authenticated;
revoke all on function public.get_customer_request(text) from public;
grant execute on function public.get_customer_request(text) to anon,authenticated;
revoke all on function public.send_customer_request_message(text,text) from public;
grant execute on function public.send_customer_request_message(text,text) to anon,authenticated;
grant select,insert,update,delete on public.request_messages,public.request_files,public.request_quotes,public.request_events to authenticated;
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('vantera-request-files','vantera-request-files',false,20971520,array['image/jpeg','image/png','image/webp','application/pdf','application/vnd.openxmlformats-officedocument.spreadsheetml.sheet','application/vnd.openxmlformats-officedocument.wordprocessingml.document'])
on conflict(id) do update set public=false,file_size_limit=20971520,allowed_mime_types=excluded.allowed_mime_types;
create policy "VANTERA admins access request files bucket" on storage.objects for all to authenticated
using(bucket_id='vantera-request-files' and exists(select 1 from public.vantera_admins a where a.user_id=(select auth.uid())))
with check(bucket_id='vantera-request-files' and exists(select 1 from public.vantera_admins a where a.user_id=(select auth.uid())));
