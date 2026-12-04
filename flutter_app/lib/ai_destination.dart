import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

/// Where a question to [h] is sent, named before the user sends: the helper's name and, for
/// a model server (llama-server, LM Studio, Ollama), its address ("llama-server · qwen3 at
/// 127.0.0.1:8080"). No helper is called local: any of them may pass a question on.
String aiDestinationLabel(RadioAiHelper h) {
  final address = h.destinationAddress;
  if (radioHelperServerName(h.id) == null || address.isEmpty) return h.name;
  return trf('{0} at {1}', [h.name, address]);
}

/// The forwarding warning for [h], shown wherever something is sent to it (never hidden
/// by the token hint setting): the server's name for a model server, else the helper's.
String aiForwardingWarning(RadioAiHelper h) => trf(
  '{0} may pass your question on to other services (for example a cloud model); Maprisma Radio cannot check this.',
  [radioHelperServerName(h.id) ?? h.name],
);

/// Always visible above the Ask button: where the question goes and that the helper may
/// pass it on.
class AiDestinationNote extends StatelessWidget {
  const AiDestinationNote({super.key, required this.helper});

  final RadioAiHelper helper;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      key: const ValueKey('ask-ai-destination'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(
            Icons.send_rounded,
            size: 15,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                trf('Your question goes to {0}.', [aiDestinationLabel(helper)]),
                key: const ValueKey('ask-ai-destination-name'),
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                aiForwardingWarning(helper),
                key: const ValueKey('ask-ai-destination-warning'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The approval asked before saved favorites go to [helper]: names the destination and
/// carries the forwarding warning. The approval is for this one helper and can be withdrawn
/// (untick "Include saved favorites").
class FavoritesApprovalCard extends StatelessWidget {
  const FavoritesApprovalCard({
    super.key,
    required this.keyPrefix,
    required this.helper,
    required this.onCancel,
    required this.onApprove,
    this.radius = 10,
  });

  final String keyPrefix;
  final RadioAiHelper helper;
  final VoidCallback onCancel;
  final VoidCallback onApprove;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final destination = aiDestinationLabel(helper);
    final small = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    return Container(
      key: ValueKey('$keyPrefix-fav-confirm'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            trf('Send saved favorites to {0}?', [destination]),
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            trf(
              'This includes your saved favorite station names (including custom nicknames) in Programme & schedule prompts sent to {0}. The approval is for this helper only and you can withdraw it any time. Without it, saved favorites are not sent.',
              [destination],
            ),
            style: small,
          ),
          const SizedBox(height: 4),
          Text(
            aiForwardingWarning(helper),
            key: ValueKey('$keyPrefix-fav-warning'),
            style: small,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton(
                key: ValueKey('$keyPrefix-fav-cancel'),
                onPressed: onCancel,
                child: Text(tr('Cancel')),
              ),
              FilledButton(
                key: ValueKey('$keyPrefix-fav-accept'),
                onPressed: onApprove,
                child: Text(tr('Include favorites')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
