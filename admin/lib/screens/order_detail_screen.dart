import 'package:flutter/material.dart';

import '../main.dart';
import '../theme.dart';
import '../widgets/doc_thumb.dart';

class OrderDetailScreen extends StatefulWidget {
  final Map<String, dynamic> order;
  const OrderDetailScreen({super.key, required this.order});

  @override
  State<OrderDetailScreen> createState() => _OrderDetailScreenState();
}

class _OrderDetailScreenState extends State<OrderDetailScreen> {
  late Future<_Data> _future;
  late String _status = widget.order['status'] as String;
  bool _settling = false;

  String get _orderId => widget.order['id'] as String;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<_Data> _load() async {
    final items = await supabase
        .from('order_items')
        .select('qty_ordered, buyer_unit_price, supplier_unit_price, line_total_buyer, '
            'line_total_supplier, products(product_code, description), suppliers(name)')
        .eq('order_id', _orderId);
    final payments = await supabase
        .from('payments')
        .select('id, amount, mode, direction, status, created_at')
        .eq('order_id', _orderId)
        .order('created_at');
    final order = await supabase
        .from('orders')
        .select('status, subtotal, extra_charges, total_amount')
        .eq('id', _orderId)
        .single();

    // Settlement figures come from the same SQL that settle_order posts, so what
    // the admin sees here is exactly what gets booked.
    List<Map<String, dynamic>> preview = const [];
    List<Map<String, dynamic>> settled = const [];
    String? settlementError;
    try {
      if (order['status'] == 'completed') {
        settled = ((await supabase
                    .from('settlements')
                    .select('supplier_payable, buyer_final_amount, admin_margin_earned, '
                        'settled_at, suppliers(name)')
                    .eq('order_id', _orderId)) as List)
            .cast<Map<String, dynamic>>();
      } else {
        preview = ((await supabase
                    .rpc('settlement_preview', params: {'p_order_id': _orderId})) as List)
            .cast<Map<String, dynamic>>();
      }
    } catch (e) {
      settlementError = '$e';
    }

    final dispatches = await supabase
        .from('dispatches')
        .select('dispatch_no, status, dispatch_date, dispatch_copy_image_url, '
            'dispatch_bill_image_url, supplier_orders!inner(order_id, suppliers(name)), '
            'dispatch_items(qty_dispatched, order_item_id, order_items(products(product_code))), '
            'receipts(confirmed_at, notes, receipt_items(order_item_id, qty_received))')
        .eq('supplier_orders.order_id', _orderId)
        .order('dispatch_no');

    return _Data(
      dispatches: (dispatches as List).cast<Map<String, dynamic>>(),
      items: (items as List).cast<Map<String, dynamic>>(),
      payments: (payments as List).cast<Map<String, dynamic>>(),
      order: order,
      preview: preview,
      settled: settled,
      settlementError: settlementError,
    );
  }

  Future<void> _reload() async {
    final d = await _load();
    setState(() {
      _status = d.order['status'] as String;
      _future = Future.value(d);
    });
  }

  void _snack(String msg) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _confirm(String paymentId, bool confirm) async {
    try {
      await supabase.rpc('confirm_payment',
          params: {'p_payment_id': paymentId, 'p_confirm': confirm});
      _snack(confirm ? 'Payment confirmed' : 'Payment rejected');
      _reload();
    } catch (e) {
      _snack('$e');
    }
  }

  Future<void> _settle(_Totals t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Settle this order?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Suppliers are credited ${money(t.supplierPayout)} for goods dispatched.'),
            const SizedBox(height: 4),
            Text(t.buyerAdjustment >= 0
                ? 'Buyer is credited ${money(t.buyerAdjustment)} back to their wallet.'
                : 'Buyer is charged a further ${money(-t.buyerAdjustment)}.'),
            const SizedBox(height: 4),
            Text('System margin: ${money(t.margin)}'),
            const SizedBox(height: 12),
            const Text('This posts to both ledgers and marks the order completed. '
                'It cannot be undone.'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Settle')),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _settling = true);
    try {
      await supabase.rpc('settle_order', params: {'p_order_id': _orderId});
      _snack('Order settled');
      await _reload();
    } catch (e) {
      _snack('$e');
    } finally {
      if (mounted) setState(() => _settling = false);
    }
  }

  /// Cancelling is only possible before any supplier has shipped (cancel_order
  /// refuses otherwise); once goods are on the way the order is settled instead.
  Future<void> _cancel() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel this order?'),
        content: const Text(
            'All ordered quantity goes back into stock and the buyer\'s checkout charge is '
            'reversed. Any payment the buyer already made stays in their wallet as credit; '
            'a payment still waiting for confirmation is rejected.\n\n'
            'This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep order')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Cancel order'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _settling = true);
    try {
      await supabase.rpc('cancel_order', params: {'p_order_id': _orderId});
      _snack('Order cancelled');
      await _reload();
    } catch (e) {
      _snack('$e');
    } finally {
      if (mounted) setState(() => _settling = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final o = widget.order;
    final cancellable = _status == 'created' || _status == 'sent_to_supplier';
    return Scaffold(
      appBar: AppBar(
        title: Text('Order #${o['order_no']}'),
        actions: [
          if (cancellable)
            TextButton.icon(
              onPressed: _settling ? null : _cancel,
              icon: const Icon(Icons.cancel_outlined),
              label: const Text('Cancel order'),
            ),
        ],
      ),
      body: FutureBuilder<_Data>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return Center(child: Text('Failed to load: ${snap.error}'));
          }
          final data = snap.data!;
          return ListView(
            padding: const EdgeInsets.all(24),
            children: [
              Text('Buyer: ${o['buyers']?['name'] ?? '—'}'),
              Text('Status: ${_status.replaceAll('_', ' ')}'),
              const SizedBox(height: 16),

              Text('Items', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 6),
              Card(
                child: DataTable(
                  columns: const [
                    DataColumn(label: Text('Product')),
                    DataColumn(label: Text('Supplier')),
                    DataColumn(label: Text('Qty'), numeric: true),
                    DataColumn(label: Text('Buyer'), numeric: true),
                    DataColumn(label: Text('Supplier ₹'), numeric: true),
                  ],
                  rows: [
                    for (final it in data.items)
                      DataRow(cells: [
                        DataCell(Text(it['products']?['product_code'] ?? '')),
                        DataCell(Text(it['suppliers']?['name'] ?? '')),
                        DataCell(Text('${it['qty_ordered']}')),
                        DataCell(Text(money(it['line_total_buyer']))),
                        DataCell(Text(money(it['line_total_supplier']))),
                      ]),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Buyer total ${money(data.order['total_amount'])}'),
                      Text('Extra ${money(data.order['extra_charges'])}',
                          style: TextStyle(color: Theme.of(context).colorScheme.outline)),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 16),
              Text('Payments', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 6),
              if (data.payments.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('No payment submitted for this order yet.'),
                  ),
                )
              else
                for (final p in data.payments)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('${money(p['amount'])} · ${p['mode']}',
                                    style: const TextStyle(fontWeight: FontWeight.w600)),
                                Text('Status: ${p['status']}',
                                    style: TextStyle(
                                        color: p['status'] == 'confirmed'
                                            ? Colors.green.shade700
                                            : p['status'] == 'rejected'
                                                ? Colors.red.shade700
                                                : Colors.orange.shade800)),
                              ],
                            ),
                          ),
                          if (p['status'] == 'pending') ...[
                            OutlinedButton(
                              onPressed: () => _confirm(p['id'] as String, false),
                              child: const Text('Reject'),
                            ),
                            const SizedBox(width: 8),
                            FilledButton(
                              onPressed: () => _confirm(p['id'] as String, true),
                              child: const Text('Confirm'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),

              const SizedBox(height: 16),
              Text('Dispatches', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 6),
              if (data.dispatches.isEmpty)
                const Card(
                  child: Padding(padding: EdgeInsets.all(16), child: Text('Nothing dispatched yet.')),
                )
              else
                for (final d in data.dispatches) _dispatchCard(d),

              const SizedBox(height: 16),
              Text('Settlement', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 6),
              _settlementSection(data),
            ],
          );
        },
      ),
    );
  }

  /// What the supplier sent (with both documents) against what the buyer recorded.
  Widget _dispatchCard(Map<String, dynamic> d) {
    final receipts = [
      for (final r in (d['receipts'] as List))
        if (r['confirmed_at'] != null) r,
    ];
    final receipt = receipts.isEmpty ? null : receipts.last;
    int? received(String itemId) {
      if (receipt == null) return null;
      for (final line in (receipt['receipt_items'] as List)) {
        if (line['order_item_id'] == itemId) return line['qty_received'] as int;
      }
      return 0;
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
                'Dispatch #${d['dispatch_no']} · ${d['supplier_orders']?['suppliers']?['name'] ?? ''}'
                ' · ${d['dispatch_date'] ?? ''}',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            for (final line in (d['dispatch_items'] as List))
              Builder(builder: (context) {
                final got = received(line['order_item_id'] as String);
                final sent = line['qty_dispatched'] as int;
                return Text(
                  '${line['order_items']?['products']?['product_code'] ?? ''}: sent $sent, '
                  '${got == null ? 'buyer has not confirmed' : 'received $got'}'
                  '${got != null && got < sent ? '  (${sent - got} SHORT)' : ''}',
                  style: TextStyle(color: got != null && got < sent ? Colors.red.shade700 : null),
                );
              }),
            if (receipt?['notes'] != null) Text('Buyer note: ${receipt['notes']}'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                DocThumb(label: 'Transport copy', url: d['dispatch_copy_image_url']),
                DocThumb(label: 'Supplier bill', url: d['dispatch_bill_image_url']),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _settlementSection(_Data data) {
    if (data.settlementError != null) {
      return _note('Settlement figures unavailable. If this is the first time, apply '
          'supabase/migrations/0009_settlement.sql in the Supabase SQL editor.\n\n'
          '${data.settlementError}');
    }
    if (_status == 'cancelled') return _note('Cancelled orders are not settled.');
    if (_status == 'completed') return _settledSummary(data.settled);

    final t = _Totals.fromPreview(data.preview, data.order);
    final open = data.preview.fold<int>(0, (s, r) => s + (r['open_dispatch_count'] as int));
    final dispatched = data.preview.fold<int>(0, (s, r) => s + (r['dispatch_count'] as int));
    final blocker = open > 0
        ? '$open dispatch${open == 1 ? '' : 'es'} not yet confirmed received by the buyer.'
        : dispatched == 0
            ? 'Nothing has been dispatched yet.'
            : null;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                columns: const [
                  DataColumn(label: Text('Supplier')),
                  DataColumn(label: Text('Ordered ₹'), numeric: true),
                  DataColumn(label: Text('Dispatched ₹'), numeric: true),
                  DataColumn(label: Text('Buyer received ₹'), numeric: true),
                  DataColumn(label: Text('Unconfirmed'), numeric: true),
                ],
                rows: [
                  for (final r in data.preview)
                    DataRow(cells: [
                      DataCell(Text('${r['supplier_name']}')),
                      DataCell(Text(money(r['ordered_supplier_value']))),
                      DataCell(Text(money(r['dispatched_value']))),
                      DataCell(Text(money(r['received_buyer_value']))),
                      DataCell(Text('${r['open_dispatch_count']}')),
                    ]),
                ],
              ),
            ),
            const Divider(),
            _line('Pay suppliers (dispatched value)', t.supplierPayout),
            _line('Buyer final amount (received + extra)', t.buyerFinal),
            _line(
                t.buyerAdjustment >= 0
                    ? 'Credit back to buyer wallet'
                    : 'Further amount due from buyer',
                t.buyerAdjustment.abs()),
            _line('System margin', t.margin, bold: true),
            const SizedBox(height: 12),
            if (blocker != null)
              Text(blocker, style: TextStyle(color: Colors.orange.shade800)),
            if (dispatched == 0 && open == 0)
              const Text('Settling now fully refunds the buyer and pays suppliers nothing.'),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: open > 0 || _settling ? null : () => _settle(t),
                icon: _settling
                    ? const SizedBox(
                        width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.done_all),
                label: const Text('Settle order'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _settledSummary(List<Map<String, dynamic>> rows) {
    num sum(String k) => rows.fold<num>(0, (s, r) => s + (r[k] as num));
    final at = rows.isEmpty ? null : '${rows.first['settled_at']}'.split('T').first;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(at == null ? 'Settled' : 'Settled on $at',
                style: TextStyle(color: Colors.green.shade700, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            for (final r in rows)
              _line('${r['suppliers']?['name'] ?? 'Supplier'} paid',
                  r['supplier_payable'] as num),
            const Divider(),
            _line('Buyer final amount', sum('buyer_final_amount')),
            _line('System margin', sum('admin_margin_earned'), bold: true),
          ],
        ),
      ),
    );
  }

  Widget _line(String label, num value, {bool bold = false}) {
    final style = bold ? const TextStyle(fontWeight: FontWeight.w600) : null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [Text(label, style: style), Text(money(value), style: style)],
      ),
    );
  }

  Widget _note(String text) =>
      Card(child: Padding(padding: const EdgeInsets.all(16), child: Text(text)));
}

/// Order-level settlement totals, mirroring the arithmetic in settle_order.
class _Totals {
  final num supplierPayout;
  final num buyerFinal;
  final num buyerAdjustment; // + credit to buyer, - further amount due
  final num margin;
  _Totals(this.supplierPayout, this.buyerFinal, this.buyerAdjustment, this.margin);

  factory _Totals.fromPreview(List<Map<String, dynamic>> rows, Map<String, dynamic> order) {
    num sum(String k) => rows.fold<num>(0, (s, r) => s + (r[k] as num));
    final extra = order['extra_charges'] as num;
    final subtotal = order['subtotal'] as num;
    final received = sum('received_buyer_value');
    final payout = sum('dispatched_value');
    return _Totals(payout, received + extra, subtotal - received - extra,
        received + extra - payout);
  }
}

class _Data {
  final List<Map<String, dynamic>> items;
  final List<Map<String, dynamic>> payments;
  final Map<String, dynamic> order;
  final List<Map<String, dynamic>> preview;
  final List<Map<String, dynamic>> settled;
  final String? settlementError;
  final List<Map<String, dynamic>> dispatches;
  _Data({
    required this.dispatches,
    required this.items,
    required this.payments,
    required this.order,
    required this.preview,
    required this.settled,
    required this.settlementError,
  });
}
