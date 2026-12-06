import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/sim_card.dart';
import '../../services/keepalive_assistant.dart';
import '../hud/hud_theme.dart';

/// Opens [uri] in the system SMS app. Only launches a draft; the user
/// presses send. Tests replace it.
Future<bool> Function(Uri uri) smsLauncher =
    (uri) => launchUrl(uri, mode: LaunchMode.externalApplication);

/// 「保号助手」 on the card's passport page: a ready keep-alive SMS for
/// carriers whose rule counts one text, and the last 24 months of activity.
class KeepAliveAssistant extends StatefulWidget {
  const KeepAliveAssistant({super.key, required this.card, this.now});

  final SimCard card;
  final DateTime? now;

  @override
  State<KeepAliveAssistant> createState() => _KeepAliveAssistantState();
}

class _KeepAliveAssistantState extends State<KeepAliveAssistant> {
  late final _template = smsTemplateFor(widget.card);
  late final _to = TextEditingController(text: widget.card.phoneNumber);
  late final _body = TextEditingController(
      text: _template?.render(widget.now ?? DateTime.now()) ?? '');

  @override
  void dispose() {
    _to.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final messenger = ScaffoldMessenger.of(context);
    bool ok;
    try {
      ok = await smsLauncher(smsUri(_to.text, _body.text));
    } on Object {
      ok = false;
    }
    if (!ok) {
      messenger
          .showSnackBar(const SnackBar(content: Text('无法打开短信应用，内容可长按复制后手动发送')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final h = context.hud;
    final t = _template;
    return Column(
      key: const Key('keepalive-assistant'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HudLabel('保号助手', color: h.muted),
        const SizedBox(height: 10),
        if (t == null)
          Text('规则库里该运营商没有「发 1 条短信即可保号」的规则，按上方保号动作操作即可',
              key: const Key('keepalive-no-template'),
              style: TextStyle(color: h.dim, fontSize: 12.5))
        else ...[
          Text(t.hint, style: TextStyle(color: h.amber, fontSize: 12.5)),
          const SizedBox(height: 8),
          TextField(
            key: const Key('keepalive-to'),
            controller: _to,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
                isDense: true,
                labelText: '收件号码（默认本卡号码，可改；须用这张卡发出）',
                border: OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('keepalive-body'),
            controller: _body,
            maxLines: 2,
            decoration: const InputDecoration(
                isDense: true, labelText: '短信内容', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: ListenableBuilder(
              listenable: _to,
              builder: (context, _) => FilledButton.icon(
                key: const Key('keepalive-sms'),
                onPressed: _to.text.trim().isEmpty ? null : _send,
                icon: const Icon(Icons.sms_outlined, size: 18),
                label: const Text('去发短信'),
              ),
            ),
          ),
          Text('只会打开系统短信并预填，不会自动发送',
              style: TextStyle(color: h.dim, fontSize: 11)),
        ],
        const SizedBox(height: 14),
        ActivityMatrix(card: widget.card, now: widget.now),
      ],
    );
  }
}

/// Monthly dot matrix of check-ins / top-ups over the last 24 months,
/// two rows of 12 (oldest top-left).
class ActivityMatrix extends StatelessWidget {
  const ActivityMatrix({super.key, required this.card, this.now});

  final SimCard card;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final h = context.hud;
    final months = activityByMonth(card, now: now);
    final active = months.where((m) => m.count > 0).length;
    String ym(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}';
    Widget dot(({DateTime month, int count}) m) => Tooltip(
          message: '${ym(m.month)} · ${m.count} 次',
          child: Container(
            key: Key('activity-${ym(m.month)}${m.count > 0 ? '-on' : ''}'),
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: m.count > 0
                  ? h.emerald.withValues(alpha: m.count > 1 ? 1 : .7)
                  : Colors.transparent,
              border: Border.all(
                  color: m.count > 0 ? h.emerald : h.dim.withValues(alpha: .6)),
            ),
          ),
        );
    return Column(
      key: const Key('activity-matrix'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('近 24 个月活跃 · $active 个月有记录',
            style: Hud.mono.copyWith(fontSize: 12, color: h.muted)),
        const SizedBox(height: 8),
        for (final row in [months.sublist(0, 12), months.sublist(12)]) ...[
          Row(children: [
            SizedBox(
                width: 56,
                child: Text(ym(row.first.month),
                    style: Hud.mono.copyWith(fontSize: 10, color: h.dim))),
            for (final m in row)
              Padding(padding: const EdgeInsets.only(right: 6), child: dot(m)),
          ]),
          const SizedBox(height: 6),
        ],
      ],
    );
  }
}

/// Post-expiry guidance on an expired card's passport page.
class GraceGuide extends StatelessWidget {
  const GraceGuide({super.key, required this.card});

  final SimCard card;

  @override
  Widget build(BuildContext context) {
    final h = context.hud;
    final g = graceInfoFor(card);
    return Container(
      key: const Key('grace-guide'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: h.rose.withValues(alpha: .6)),
        color: h.rose.withValues(alpha: .08),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        HudLabel('已过期 · 宽限期与恢复', color: h.rose),
        const SizedBox(height: 8),
        if (g == null)
          Text('规则库暂无该运营商的宽限期资料，请尽快联系运营商确认能否恢复',
              key: const Key('grace-unknown'),
              style: TextStyle(fontSize: 12.5, color: h.muted))
        else ...[
          Text('宽限期：${g.period}', style: const TextStyle(fontSize: 12.5)),
          const SizedBox(height: 4),
          Text('恢复：${g.recovery}', style: const TextStyle(fontSize: 12.5)),
          const SizedBox(height: 4),
          SelectableText('来源 ${g.source}',
              style: Hud.mono.copyWith(fontSize: 10.5, color: h.sky)),
        ],
      ]),
    );
  }
}
