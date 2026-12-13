import 'package:flutter/material.dart';

/// Thumbnail of an uploaded dispatch document; tap to view it full size.
class DocThumb extends StatelessWidget {
  final String label;
  final String? url;
  const DocThumb({super.key, required this.label, required this.url});

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).textTheme.bodySmall;
    if (url == null || url!.isEmpty) {
      return Text('$label: not uploaded', style: muted);
    }
    return InkWell(
      onTap: () => showDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
          insetPadding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppBar(title: Text(label), automaticallyImplyLeading: false, actions: [
                IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
              ]),
              Flexible(child: InteractiveViewer(maxScale: 6, child: Image.network(url!))),
            ],
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.network(
              url!,
              width: 110,
              height: 80,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const SizedBox(
                  width: 110, height: 80, child: Center(child: Icon(Icons.broken_image_outlined))),
            ),
          ),
          Text(label, style: muted),
        ],
      ),
    );
  }
}
