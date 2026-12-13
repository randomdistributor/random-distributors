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
  late Future<_OrderData> _future;

  String get _orderId => widget.order['id'] as String;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<_OrderData> _load() async {
    final items = await supabase
        .from('buyer_order_items')
        .select('id, product_code, description, qty_ordered, buyer_unit_price, line_total_buyer')
        .eq('order_id', _orderId);
    final dispatches = await supabase
        .from('buyer_dispatches')
        .select('id, dispatch_no, status, dispatch_date, dispatch_copy_image_url')
        .eq('order_id', _orderId)
        .order('dispatch_no');
    final payments = await supabase
        .from('payments')
        .select('amount, mode, status')
        .eq('order_id', _orderId)
        .order('created_at');
    final order =
        await supabase.from('orders').select('status').eq('id', _orderId).single();

    final dispatchList = (dispatches as List).cast<Map<String, dynamic>>();
    final dispatchItems = dispatchList.isEmpty
        ? <Map<String, dynamic>>[]
        : ((await supabase
                    .from('buyer_dispatch_items')
                    .select('dispatch_id, order_item_id, product_code, description, qty_dispatched')
                    .inFilter('dispatch_id', [for (final d in dispatchList) d['id']])) as List)
            .cast<Map<String, dynamic>>();

    // what the buyer has already recorded as received, per dispatch and order line
    final received = <String, Map<String, int>>{};
    if (dispatchList.isNotEmpty) {
      final receipts = await supabase
          .from('receipts')
          .select('dispatch_id, receipt_items(order_item_id, qty_received)')
          .inFilter('dispatch_id', [for (final d in dispatchList) d['id']])
          .not('confirmed_at', 'is', null);
      for (final r in (receipts as List)) {
        received[r['dispatch_id'] as String] = {
          for (final line in (r['receipt_items'] as List))
            line['order_item_id'] as String: line['qty_received'] as int,
        };
      }
    }

    return _OrderData(
      received: received,
      items: (items as List).cast<Map<String, dynamic>>(),
      dispatches: dispatchList,
      dispatchItems: dispatchItems,
      payments: (payments as List).cast<Map<String, dynamic>>(),
      status: order['status'] as String,
    );
  }

  Future<void> _reload() async {
    final d = await _load();
    setState(() => _future = Future.value(d));
  }

  Future<void> _confirmReceipt(
      Map<String, dynamic> dispatch, List<Map<String, dynamic>> lines) async {
    final result = await showDialog<_Receipt>(
      context: context,
      builder: (_) => _ReceiveDialog(lines: lines),
    );
    if (result == null) return;

    try {
      final buyer = await supabase
          .from('buyers')
          .select('id')
          .eq('profile_id', supabase.auth.currentUser!.id)
          .single();
      // Save the lines first and mark the receipt confirmed last, so a failure
      // half way never counts as a confirmed receipt of nothing.
      final receipt = await supabase
          .from('receipts')
          .insert({
            'dispatch_id': dispatch['id'],
            'buyer_id': buyer['id'],
            'notes': result.note.isEmpty ? null : result.note,
          })
          .select('id')
          .single();
      await supabase.from('receipt_items').insert([
        for (final entry in result.quantities.entries)
          {'receipt_id': receipt['id'], 'order_item_id': entry.key, 'qty_received': entry.value},
      ]);
      await supabase
          .from('receipts')
          .update({'confirmed_at': DateTime.now().toIso8601String()})
          .eq('id', receipt['id']);

      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Receipt recorded')));
        _reload();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Failed: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Order #${widget.order['order_no']}'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: _reload,
          ),
        ],
      ),
      body: FutureBuilder<_OrderData>(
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
            padding: const EdgeInsets.all(16),
            children: [
              Text('Status: ${data.status.replaceAll('_', ' ')}'),
              const SizedBox(height: 12),
              Text('Items', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 6),
              Card(
                child: Column(
                  children: [
                    for (final it in data.items)
                      ListTile(
                        title: Text(it['description'] ?? it['product_code'] ?? ''),
                        subtitle: Text('${money(it['buyer_unit_price'])} × ${it['qty_ordered']}'),
                        trailing: Text(money(it['line_total_buyer'])),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Text('Payment', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 6),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: data.payments.isEmpty
                      ? const Text('No payment submitted.')
                      : Column(
                          children: [
                            for (final p in data.payments)
                              Row(
                                children: [
                                  Expanded(child: Text('${money(p['amount'])} · ${p['mode']}')),
                                  Text(
                                    '${p['status']}',
                                    style: TextStyle(
                                      color: p['status'] == 'confirmed'
                                          ? Colors.green.shade700
                                          : p['status'] == 'rejected'
                                              ? Colors.red.shade700
                                              : Colors.orange.shade800,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                          ],
                        ),
                ),
              ),
              const SizedBox(height: 16),
              Text('Dispatches', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 6),
              if (data.dispatches.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('Not dispatched yet.'),
                  ),
                )
              else
                for (final d in data.dispatches)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text('Dispatch #${d['dispatch_no']}',
                                  style: const TextStyle(fontWeight: FontWeight.w600)),
                              const Spacer(),
                              Chip(
                                label: Text('${d['status']}'.replaceAll('_', ' ')),
                                visualDensity: VisualDensity.compact,
                              ),
                            ],
                          ),
                          if (d['dispatch_date'] != null) Text('Date: ${d['dispatch_date']}'),
                          for (final di in data.dispatchItems)
                            if (di['dispatch_id'] == d['id'])
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Row(
                                  children: [
                                    Expanded(
                                        child: Text(di['description'] ?? di['product_code'] ?? '')),
                                    Text(
                                        data.received[d['id']] == null
                                            ? 'Sent ${di['qty_dispatched']}'
                                            : 'Received ${data.received[d['id']]![di['order_item_id']] ?? 0} of ${di['qty_dispatched']}',
                                        style: const TextStyle(fontWeight: FontWeight.w600)),
                                  ],
                                ),
                              ),
                          const SizedBox(height: 8),
                          DocThumb(label: 'Transport copy', url: d['dispatch_copy_image_url']),
                          const SizedBox(height: 8),
                          if (d['status'] != 'received' && data.received[d['id']] == null)
                            FilledButton.tonal(
                              onPressed: () => _confirmReceipt(d, [
                                for (final di in data.dispatchItems)
                                  if (di['dispatch_id'] == d['id']) di,
                              ]),
                              child: const Text('Record what arrived'),
                            ),
                        ],
                      ),
                    ),
                  ),
            ],
          );
        },
      ),
    );
  }
}

class _Receipt {
  final Map<String, int> quantities;
  final String note;
  _Receipt(this.quantities, this.note);
}

/// Asks how much of each item actually arrived; defaults to everything sent.
class _ReceiveDialog extends StatefulWidget {
  final List<Map<String, dynamic>> lines;
  const _ReceiveDialog({required this.lines});

  @override
  State<_ReceiveDialog> createState() => _ReceiveDialogState();
}

class _ReceiveDialogState extends State<_ReceiveDialog> {
  late final Map<String, TextEditingController> _qty = {
    for (final l in widget.lines)
      l['order_item_id'] as String: TextEditingController(text: '${l['qty_dispatched']}'),
  };
  final _note = TextEditingController();
  String? _error;

  void _save() {
    final quantities = <String, int>{};
    for (final l in widget.lines) {
      final sent = l['qty_dispatched'] as int;
      final q = int.tryParse(_qty[l['order_item_id']]!.text.trim());
      if (q == null || q < 0 || q > sent) {
        setState(() => _error = 'Enter 0 to $sent for ${l['product_code']}.');
        return;
      }
      quantities[l['order_item_id'] as String] = q;
    }
    Navigator.pop(context, _Receipt(quantities, _note.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('What arrived?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Lower a number if something is missing or damaged. '
                'This cannot be changed later.'),
            for (final l in widget.lines)
              TextField(
                controller: _qty[l['order_item_id']],
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                    labelText: '${l['description'] ?? l['product_code']} (sent ${l['qty_dispatched']})'),
              ),
            TextField(
              controller: _note,
              decoration: const InputDecoration(labelText: 'Note (what was wrong)'),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Back')),
        FilledButton(onPressed: _save, child: const Text('Confirm')),
      ],
    );
  }
}

class _OrderData {
  final Map<String, Map<String, int>> received;
  final List<Map<String, dynamic>> items;
  final List<Map<String, dynamic>> dispatches;
  final List<Map<String, dynamic>> dispatchItems;
  final List<Map<String, dynamic>> payments;
  final String status;
  _OrderData({
    required this.received,
    required this.items,
    required this.dispatches,
    required this.dispatchItems,
    required this.payments,
    required this.status,
  });
}
