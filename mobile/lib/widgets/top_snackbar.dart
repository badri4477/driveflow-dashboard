import 'dart:async';

import 'package:flutter/material.dart';

import '../main.dart' show rootNavigatorKey;

/// Shows a [SnackBar]'s content as a toast pinned to the top of the screen
/// (below the status bar) instead of Flutter's bottom SnackBar. Every toast
/// in the app goes through here so placement is consistent. A new toast
/// replaces the current one; swipe up or tap the action to dismiss.
OverlayEntry? _current;
Timer? _timer;

void hideTopSnackBar() {
  _timer?.cancel();
  _timer = null;
  _current?.remove();
  _current = null;
}

void showTopSnackBar(SnackBar snackBar) {
  final overlay = rootNavigatorKey.currentState?.overlay;
  if (overlay == null) return;
  hideTopSnackBar();

  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (context) => _TopToast(
      snackBar: snackBar,
      onDismiss: () {
        if (identical(_current, entry)) hideTopSnackBar();
      },
    ),
  );
  _current = entry;
  overlay.insert(entry);
  _timer = Timer(snackBar.duration, () {
    if (identical(_current, entry)) hideTopSnackBar();
  });
}

class _TopToast extends StatefulWidget {
  const _TopToast({required this.snackBar, required this.onDismiss});

  final SnackBar snackBar;
  final VoidCallback onDismiss;

  @override
  State<_TopToast> createState() => _TopToastState();
}

class _TopToastState extends State<_TopToast> {
  bool _shown = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _shown = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sb = widget.snackBar;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final bg = sb.backgroundColor ??
        theme.snackBarTheme.backgroundColor ??
        theme.colorScheme.inverseSurface;
    final fg = theme.colorScheme.onInverseSurface;
    final action = sb.action;

    return Positioned(
      top: MediaQuery.paddingOf(context).top + 8,
      left: 16,
      right: 16,
      child: AnimatedSlide(
        offset: _shown ? Offset.zero : const Offset(0, -0.4),
        duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
        child: AnimatedOpacity(
          opacity: _shown ? 1 : 0,
          duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
          child: Dismissible(
            key: UniqueKey(),
            direction: DismissDirection.up,
            onDismissed: (_) => widget.onDismiss(),
            child: Material(
              color: bg,
              elevation: 6,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                child: Row(
                  children: [
                    Expanded(
                      child: DefaultTextStyle.merge(
                        style: TextStyle(color: fg, fontSize: 14),
                        child: sb.content,
                      ),
                    ),
                    if (action != null)
                      TextButton(
                        onPressed: () {
                          widget.onDismiss();
                          action.onPressed();
                        },
                        child: Text(
                          action.label,
                          style: TextStyle(
                            color: action.textColor ?? theme.colorScheme.inversePrimary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
