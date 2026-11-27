-- 0009 — Settlement, made safe to drive from the admin UI. Apply after 0008.
--
-- Fixes found while building the admin settlement screen:
--   1. settle_order could be run twice, posting every ledger entry again.
--   2. A buyer could confirm the same dispatch more than once (the dispatch never
--      left 'dispatched', so the Confirm button stayed visible), and every copy
--      counted toward the received value.
--   3. Privacy wall: suppliers could SELECT their settlements rows, which carry
--      buyer_final_amount and admin_margin_earned — i.e. the buyer-side price.
--   4. With several suppliers on one order, buyer_final_amount / admin_margin_earned
--      were order totals copied onto every supplier row, so summing them overcounted.

-- ---------------------------------------------------------------------------
-- (2) Confirming receipt marks the dispatch received; a second confirm is refused.
-- ---------------------------------------------------------------------------
create or replace function trg_receipt_confirmed() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.confirmed_at is not null then
    if exists (select 1 from receipts
               where dispatch_id = new.dispatch_id and confirmed_at is not null and id <> new.id) then
      raise exception 'this dispatch has already been confirmed';
    end if;
    update dispatches set status = 'received' where id = new.dispatch_id;
  end if;
  return new;
end $$;

drop trigger if exists t_receipt_confirmed on receipts;
create trigger t_receipt_confirmed before insert or update of confirmed_at on receipts
  for each row execute function trg_receipt_confirmed();

-- backfill dispatches the buyer already confirmed
update dispatches d set status = 'received'
 where d.status <> 'received'
   and exists (select 1 from receipts r where r.dispatch_id = d.id and r.confirmed_at is not null);

-- ---------------------------------------------------------------------------
-- (3) Suppliers see settlement through their own ledger only, never this table.
-- ---------------------------------------------------------------------------
drop policy if exists p_settlements_self on settlements;

-- ---------------------------------------------------------------------------
-- settlement_preview: per-supplier figures for one order. The admin screen shows
-- exactly these numbers and settle_order posts exactly these numbers.
--   dispatched_value      supplier is paid this (dispatched qty x supplier price)
--   received_buyer_value  buyer is charged this (received qty x buyer price), counting
--                         only the latest confirmed receipt per dispatch and never
--                         more than was dispatched
--   open_dispatch_count   dispatches the buyer hasn't confirmed yet (blocks settling)
-- ---------------------------------------------------------------------------
create or replace function settlement_preview(p_order_id uuid)
returns table (
  supplier_order_id      uuid,
  supplier_id            uuid,
  supplier_name          text,
  supplier_order_no      bigint,
  ordered_supplier_value numeric,
  dispatched_value       numeric,
  ordered_buyer_value    numeric,
  received_buyer_value   numeric,
  dispatch_count         int,
  open_dispatch_count    int
)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  if not is_admin() then raise exception 'admin only'; end if;

  return query
  with
  order_dispatches as (
    select d.id, d.supplier_order_id
    from dispatches d
    join supplier_orders so on so.id = d.supplier_order_id
    where so.order_id = p_order_id and d.status <> 'draft'
  ),
  last_receipt as (
    select distinct on (r.dispatch_id) r.dispatch_id, r.id as receipt_id
    from receipts r
    where r.confirmed_at is not null
      and r.dispatch_id in (select id from order_dispatches)
    order by r.dispatch_id, r.confirmed_at desc, r.created_at desc
  ),
  dispatch_lines as (
    select od.supplier_order_id, di.dispatch_id, di.order_item_id,
           sum(di.qty_dispatched)                 as qty_dispatched,
           sum(di.qty_dispatched * di.unit_price) as dispatched_value
    from dispatch_items di
    join order_dispatches od on od.id = di.dispatch_id
    group by od.supplier_order_id, di.dispatch_id, di.order_item_id
  ),
  received_lines as (
    select dl.supplier_order_id,
           least(coalesce(sum(ri.qty_received), 0), dl.qty_dispatched) * oi.buyer_unit_price
             as received_value
    from dispatch_lines dl
    join last_receipt lr on lr.dispatch_id = dl.dispatch_id
    join order_items oi  on oi.id = dl.order_item_id
    left join receipt_items ri on ri.receipt_id = lr.receipt_id
                              and ri.order_item_id = dl.order_item_id
    group by dl.supplier_order_id, dl.dispatch_id, dl.order_item_id,
             dl.qty_dispatched, oi.buyer_unit_price
  )
  select so.id, so.supplier_id, s.name, so.supplier_order_no,
    (select coalesce(sum(oi.line_total_supplier), 0) from order_items oi where oi.supplier_order_id = so.id),
    (select coalesce(sum(dl.dispatched_value), 0)    from dispatch_lines dl where dl.supplier_order_id = so.id),
    (select coalesce(sum(oi.line_total_buyer), 0)    from order_items oi where oi.supplier_order_id = so.id),
    (select coalesce(sum(rl.received_value), 0)      from received_lines rl where rl.supplier_order_id = so.id),
    (select count(*)::int from order_dispatches od where od.supplier_order_id = so.id),
    (select count(*)::int from order_dispatches od
      where od.supplier_order_id = so.id
        and not exists (select 1 from last_receipt lr where lr.dispatch_id = od.id))
  from supplier_orders so
  join suppliers s on s.id = so.supplier_id
  where so.order_id = p_order_id
  order by so.supplier_order_no;
end $$;

grant execute on function settlement_preview(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- settle_order: replaces the 0003 version. Settles supplier on DISPATCHED value,
-- buyer on RECEIVED value; admin keeps the difference. Refuses to run twice or
-- while any dispatch is still unconfirmed. Extra charges are booked on the first
-- supplier's settlement row so per-row sums add up to the order total.
-- ---------------------------------------------------------------------------
create or replace function settle_order(p_order_id uuid) returns void
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare
  v_order    orders%rowtype;
  r          record;
  v_extra    numeric(14,2);
  v_received numeric(14,2) := 0;
  v_first    boolean := true;
  v_buyer_adj numeric(14,2);
begin
  if not is_admin() then raise exception 'admin only'; end if;

  select * into v_order from orders where id = p_order_id for update;
  if not found then raise exception 'order not found'; end if;
  if v_order.status in ('completed', 'cancelled') then
    raise exception 'order is already %', v_order.status;
  end if;
  if exists (select 1 from settlements where order_id = p_order_id) then
    raise exception 'order is already settled';
  end if;
  if exists (select 1 from settlement_preview(p_order_id) where open_dispatch_count > 0) then
    raise exception 'some dispatches are not yet confirmed as received by the buyer';
  end if;

  for r in select * from settlement_preview(p_order_id) loop
    v_extra := case when v_first then v_order.extra_charges else 0 end;

    insert into settlements(order_id, supplier_id, supplier_payable, buyer_final_amount,
                            admin_margin_earned, settled_at)
    values (p_order_id, r.supplier_id, r.dispatched_value, r.received_buyer_value + v_extra,
            r.received_buyer_value + v_extra - r.dispatched_value, now());

    if r.dispatched_value > 0 then
      insert into ledger_entries(party_type, party_id, order_id, type, amount, note)
      values ('supplier', r.supplier_id, p_order_id, 'settlement', r.dispatched_value,
              'Settlement for dispatched goods');
    end if;

    v_received := v_received + r.received_buyer_value;
    v_first := false;
  end loop;

  -- buyer was charged the full subtotal at checkout; final due = received + extra.
  -- positive = credit back (short supply), negative = extra still owed.
  v_buyer_adj := (v_order.subtotal - v_received) - v_order.extra_charges;
  if v_buyer_adj <> 0 then
    insert into ledger_entries(party_type, party_id, order_id, type, amount, note)
    values ('buyer', v_order.buyer_id, p_order_id, 'settlement', v_buyer_adj,
            'Order settlement: received-value reconciliation and extra charges');
  end if;

  update orders          set status = 'completed' where id = p_order_id;
  update supplier_orders set status = 'closed'    where order_id = p_order_id;
end $$;

grant execute on function settle_order(uuid) to authenticated;
