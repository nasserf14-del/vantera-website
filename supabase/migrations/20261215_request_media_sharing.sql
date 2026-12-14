-- VANTERA request media sharing (images and videos)
alter table public.request_files drop constraint if exists request_files_file_kind_check;
alter table public.request_files add constraint request_files_file_kind_check
 check (file_kind in ('sample','invoice','quotation','inspection','shipping','attachment','video','packaging'));
update storage.buckets
 set file_size_limit=104857600,
     allowed_mime_types=array[
       'image/jpeg','image/png','image/webp',
       'video/mp4','video/webm','video/quicktime',
       'application/pdf',
       'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
       'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
     ]
 where id='vantera-request-files';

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
 'files',coalesce((select jsonb_agg(jsonb_build_object('id',f.id,'file_name',f.file_name,'file_kind',f.file_kind,'mime_type',f.mime_type,'customer_url',f.customer_url,'message_id',f.message_id,'created_at',f.created_at) order by f.created_at desc) from public.request_files f where f.request_id=r.id and f.customer_url is not null),'[]'::jsonb),
 'events',coalesce((select jsonb_agg(jsonb_build_object('id',e.id,'event_type',e.event_type,'status',e.status,'note',e.note,'created_at',e.created_at) order by e.created_at) from public.request_events e where e.request_id=r.id),'[]'::jsonb));
end; $$;
