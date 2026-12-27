import 'package:flutter/material.dart';

/// Start near today even when imported records span years. Keep the user's
/// horizontal scroll position as long as the chart's origin stays the same.
class DeadlineAxis extends StatefulWidget {
  const DeadlineAxis({super.key, required this.todayX, required this.child});
  final double todayX;
  final Widget child;

  @override
  State<DeadlineAxis> createState() => _DeadlineAxisState();
}

class _DeadlineAxisState extends State<DeadlineAxis> {
  late final _controller = ScrollController(
    initialScrollOffset: (widget.todayX - 30).clamp(0.0, double.infinity),
    keepScrollOffset: false,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    controller: _controller,
    scrollDirection: Axis.horizontal,
    child: widget.child,
  );
}
