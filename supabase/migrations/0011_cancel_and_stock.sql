-- Random Distributors — order cancellation + stock restore.
-- Apply after 0010.
--
-- 1. cancel_order(): admin cancels an order that no supplier has shipped against yet.
--    Stock goes back on the shelf, the buyer's checkout charge is reversed, any
--    still-pending payment is rejected (confirmed payments stay as wallet credit).
-- 2. settle_order(): same as 0009, plus quantity that was ordered but never dispatched
--    (short supply) goes back into products.available_qty.

-- ---------------------------------------------------------------------------
-- cancel_order
-- ---------------------------------------------------------------------------
create or replace function cancel_order(p_order_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare
  v_order orders%rowtype;
begin
  if not is_admin() then raise exception 'admin only'; end if;

  select * into v_order from orders where id = p_order_id for update;
  if not found then raise exception 'order not found'; end if;
  if v_order.status in ('completed', 'cancelled') then
    raise exception 'order is already %', v_order.status;
  end if;
  if exists (
    select 1 from dispatches d
      join supplier_orders so on so.id = d.supplier_order_id
     where so.order_id = p_order_id and d.status <> 'draft'
  ) then
    raise exception 'goods have already been dispatched on this order - settle it instead of cancelling';
  end if;

  -- throw away any unsent draft dispatches
  delete from dispatches d
   using supplier_orders so
   where so.id = d.supplier_order_id and so.order_id = p_order_id;

  -- put every ordered unit back on the shelf
  update products p
     set available_qty = p.available_qty + q.qty
    from (select product_id, sum(qty_ordered)::integer as qty
            from order_items where order_id = p_order_id group by product_id) q
   where p.id = q.product_id;

  -- reverse the checkout charge (checkout booked -subtotal)
  if v_order.subtotal <> 0 then
    insert into ledger_entries(party_type, party_id, order_id, type, amount, note)
    values ('buyer', v_order.buyer_id, p_order_id, 'adjustment', v_order.subtotal,
            'Order cancelled: checkout charge reversed');
  end if;

  -- a payment nobody confirmed yet should not be confirmable on a dead order
  update payments set status = 'rejected'
   where order_id = p_order_id and status = 'pending';

  update orders          set status = 'cancelled' where id = p_order_id;
  update supplier_orders set status = 'closed'    where order_id = p_order_id;
end $$;

grant execute on function cancel_order(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- settle_order: 0009 version + stock restore for undispatched quantity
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

  -- ordered but never dispatched -> back on the shelf
  update products p
     set available_qty = p.available_qty + q.qty
    from (
      select oi.product_id,
             sum(oi.qty_ordered - coalesce(d.qty, 0))::integer as qty
        from order_items oi
        left join (
          select di.order_item_id, sum(di.qty_dispatched) as qty
            from dispatch_items di
            join dispatches dd on dd.id = di.dispatch_id and dd.status <> 'draft'
           group by di.order_item_id
        ) d on d.order_item_id = oi.id
       where oi.order_id = p_order_id
       group by oi.product_id
    ) q
   where p.id = q.product_id and q.qty > 0;

  update orders          set status = 'completed' where id = p_order_id;
  update supplier_orders set status = 'closed'    where order_id = p_order_id;
end $$;

grant execute on function settle_order(uuid) to authenticated;
