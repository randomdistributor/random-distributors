-- 0010 — Order / supplier-order status follows what was actually dispatched.
-- Apply after 0009.
--
-- Before: the supplier app always set its order to 'partially_dispatched', even when
-- everything shipped, and the buyer-side order stayed 'sent_to_supplier' for good.
-- Now a trigger on dispatch_items recomputes both from quantities:
--   supplier order:  partially_dispatched  |  fully_dispatched (all ordered qty sent)
--   buyer order:     partially_dispatched  |  fully_dispatched (every supplier done)
-- 'closed' / 'completed' / 'cancelled' (set by settlement or cancellation) are never
-- overwritten.

create or replace function refresh_dispatch_status(p_supplier_order_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_order   uuid;
  v_ordered bigint;
  v_sent    bigint;
begin
  select order_id into v_order from supplier_orders where id = p_supplier_order_id;
  if v_order is null then return; end if;

  select coalesce(sum(qty_ordered), 0) into v_ordered
    from order_items where supplier_order_id = p_supplier_order_id;
  select coalesce(sum(di.qty_dispatched), 0) into v_sent
    from dispatch_items di
    join dispatches d on d.id = di.dispatch_id
   where d.supplier_order_id = p_supplier_order_id and d.status <> 'draft';

  if v_sent > 0 then
    update supplier_orders
       set status = case when v_sent >= v_ordered then 'fully_dispatched'
                         else 'partially_dispatched' end::supplier_order_status
     where id = p_supplier_order_id and status <> 'closed';
  end if;

  update orders o
     set status = case
           when not exists (select 1 from supplier_orders so
                             where so.order_id = o.id
                               and so.status not in ('fully_dispatched', 'closed'))
             then 'fully_dispatched'
           else 'partially_dispatched' end::order_status
   where o.id = v_order
     and o.status in ('created', 'sent_to_supplier', 'partially_dispatched', 'fully_dispatched')
     and exists (select 1 from supplier_orders so
                  where so.order_id = o.id
                    and so.status in ('partially_dispatched', 'fully_dispatched'));
end $$;

-- internal helper: only the trigger calls it
revoke execute on function refresh_dispatch_status(uuid) from public, anon, authenticated;

create or replace function trg_dispatch_items_status() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform refresh_dispatch_status(d.supplier_order_id)
     from dispatches d where d.id = new.dispatch_id;
  return null;
end $$;

drop trigger if exists t_dispatch_items_status on dispatch_items;
create trigger t_dispatch_items_status after insert or update on dispatch_items
  for each row execute function trg_dispatch_items_status();

-- backfill every order that already has dispatches
select refresh_dispatch_status(so.id)
  from supplier_orders so
 where exists (select 1 from dispatches d where d.supplier_order_id = so.id);
