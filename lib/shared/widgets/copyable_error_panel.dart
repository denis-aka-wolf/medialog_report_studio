import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Error message with full-text selection and one-click copying.
class CopyableErrorPanel extends StatelessWidget {
  const CopyableErrorPanel({
    required this.message,
    this.title,
    this.compact = false,
    super.key,
  });

  final String message;
  final String? title;
  final bool compact;

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: message));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Полный текст ошибки скопирован.'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final errorBackground = Color.alphaBlend(
      scheme.error.withValues(alpha: 0.10),
      scheme.surfaceContainerLow,
    );
    const errorAccent = Color(0xFFFF3B30);
    final errorForeground = scheme.onSurface;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(compact ? 10 : 14),
      decoration: BoxDecoration(
        color: errorBackground,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: errorAccent, width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null || !compact)
            Row(
              children: [
                const Icon(
                  Icons.error_outline,
                  color: errorAccent,
                  size: 22,
                ),
                const SizedBox(width: 8),
                if (title != null)
                  Expanded(
                    child: Text(
                      title!,
                      style: TextStyle(
                        color: errorForeground,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  )
                else
                  const Spacer(),
                IconButton(
                  tooltip: 'Скопировать весь текст ошибки',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _copy(context),
                  icon: const Icon(Icons.copy, size: 18),
                ),
              ],
            )
          else
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                tooltip: 'Скопировать весь текст ошибки',
                visualDensity: VisualDensity.compact,
                onPressed: () => _copy(context),
                icon:
                    Icon(Icons.copy, size: 18, color: scheme.onSurfaceVariant),
              ),
            ),
          SelectableText(
            message,
            style: TextStyle(
              color: errorForeground,
              fontFamily: 'Consolas',
              fontSize: 12,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }
}
