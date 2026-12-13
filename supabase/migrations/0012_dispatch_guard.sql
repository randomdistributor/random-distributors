-- Random Distributors — a supplier can never dispatch more than was ordered.
-- Apply after 0011.
--
-- The supplier app already limits each dispatch to the remaining quantity; this
-- enforces the same rule in the database, across any number of dispatches.

create or replace function check_dispatch_item() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_item    order_items%rowtype;
  v_so      uuid;
  v_already integer;
begin
  -- lock the order line so two dispatches cannot both claim the same quantity
  select * into v_item from order_items where id = new.order_item_id for update;
  if not found then raise exception 'order item not found'; end if;

  select supplier_order_id into v_so from dispatches where id = new.dispatch_id;
  if v_so is distinct from v_item.supplier_order_id then
    raise exception 'this item does not belong to this order';
  end if;

  select coalesce(sum(qty_dispatched), 0) into v_already
    from dispatch_items
   where order_item_id = new.order_item_id and id <> new.id;

  if v_already + new.qty_dispatched > v_item.qty_ordered then
    raise exception 'only % left to dispatch', v_item.qty_ordered - v_already;
  end if;
  return new;
end $$;

drop trigger if exists trg_dispatch_item_guard on dispatch_items;
create trigger trg_dispatch_item_guard before insert or update on dispatch_items
  for each row execute function check_dispatch_item();
