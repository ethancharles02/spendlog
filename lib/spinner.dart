import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PredictiveBackEvent;

int _covers = 0;

/// Ignores Back while [withSpinner] covers the screen. Add it before runApp: the first observer gets Back first.
class SpinnerBlocksBack with WidgetsBindingObserver {
  @override
  Future<bool> didPopRoute() async => _covers > 0;

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) => _covers > 0;
}

/// Covers the screen with a spinner and [label] until [work] ends. Also blocks taps, so nothing starts twice.
/// It is an overlay, not a route, because a sign-out closes all routes. [work] must always end.
Future<T> withSpinner<T>(BuildContext context, String label, Future<T> Function() work) async {
  final entry = OverlayEntry(
    builder: (_) => Stack(
      children: [
        const ModalBarrier(dismissible: false),
        _Late(
          child: ColoredBox(
            color: Colors.black54,
            child: Center(
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(),
                      const SizedBox(width: 24),
                      Flexible(child: Text(label)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
  Overlay.of(context, rootOverlay: true).insert(entry);
  _covers++;
  try {
    return await work();
  } finally {
    _covers--;
    entry.remove();
    entry.dispose();
  }
}

/// The body of a page without data yet: a spinner, or a button to try again when the load failed.
class Loading extends StatelessWidget {
  const Loading({super.key, required this.failed, required this.retry});
  final bool failed;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => Center(
    child: failed ? FilledButton(onPressed: retry, child: const Text('Try again')) : const CircularProgressIndicator(),
  );
}

class SmallSpinner extends StatelessWidget {
  const SmallSpinner({super.key});

  @override
  Widget build(BuildContext context) =>
      const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2));
}

/// Shows [child] after a quarter of a second, so that a fast action does not flash a spinner.
class _Late extends StatelessWidget {
  const _Late({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder(
    tween: Tween(begin: 0.0, end: 1.0),
    duration: const Duration(milliseconds: 400),
    curve: const Interval(0.6, 1),
    builder: (_, opacity, child) => Opacity(opacity: opacity, child: child),
    child: child,
  );
}
