/// 旧版界面 · 编辑弹窗：居中限定宽度（≈640px）模态，双列日期行，
/// 内部滚动，底部取消/保存。字段顺序对齐原版 openForm。
library;

import 'package:flutter/material.dart';

import '../direction_picker.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models.dart';
import '../../domain/rules.dart';
import '../../state/providers.dart';
import '../widgets.dart' show appToast;
import 'widgets.dart';

class LegacyCompDialog extends ConsumerStatefulWidget {
  const LegacyCompDialog({super.key, this.existing, required this.palette});
  final Competition? existing;
  final LegacyPalette palette;

  @override
  ConsumerState<LegacyCompDialog> createState() => _LegacyCompDialogState();
}

class _LegacyCompDialogState extends ConsumerState<LegacyCompDialog> {
  late final TextEditingController _name;
  late final TextEditingController _organizer;
  late final TextEditingController _website;
  Set<String> _directions = {};
  late final TextEditingController _category;
  late final TextEditingController _deadlineNote;
  late final TextEditingController _requirements;
  late final TextEditingController _deliverables;
  late final TextEditingController _milestones;
  late final TextEditingController _subMethod;
  late final TextEditingController _subTarget;
  late final TextEditingController _subContact;
  late final TextEditingController _subFee;
  late final TextEditingController _fmtTypes;
  late final TextEditingController _fmtSize;
  late final TextEditingController _fmtNaming;
  late final TextEditingController _tags;
  late final TextEditingController _notes;
  DateTime? _deadline;
  DateTime? _signupStart;
  DateTime? _signupEnd;

  @override
  void initState() {
    super.initState();
    final c = widget.existing;
    _name = TextEditingController(text: c?.name ?? '');
    _organizer = TextEditingController(text: c?.organizer ?? '');
    _website = TextEditingController(text: c?.website ?? '');
    _category = TextEditingController(text: c?.category ?? '');
    _directions = (c?.extra['directions'] as List? ?? [])
        .map((v) => '$v')
        .toSet();
    _deadlineNote = TextEditingController(text: c?.deadlineNote ?? '');
    _requirements = TextEditingController(text: c?.requirements ?? '');
    _deliverables = TextEditingController(
      text: c?.deliverables.map((d) => '$d').join('\n') ?? '',
    );
    _milestones = TextEditingController(
      text:
          c?.milestones.map((m) => '${m.name}:${dateIso(m.date)}').join('\n') ??
          '',
    );
    _subMethod = TextEditingController(
      text: '${c?.submission['method'] ?? ''}',
    );
    _subTarget = TextEditingController(
      text: '${c?.submission['target'] ?? ''}',
    );
    _subContact = TextEditingController(
      text: '${c?.submission['contact'] ?? ''}',
    );
    _subFee = TextEditingController(text: '${c?.submission['fee'] ?? ''}');
    _fmtTypes = TextEditingController(
      text: (c?.format['file_types'] as List? ?? []).join(', '),
    );
    _fmtSize = TextEditingController(
      text: c?.format['max_size_mb']?.toString() ?? '',
    );
    _fmtNaming = TextEditingController(text: '${c?.format['naming'] ?? ''}');
    _tags = TextEditingController(
      text: c?.tags.map((t) => '$t').join(', ') ?? '',
    );
    _notes = TextEditingController(text: c?.notes ?? '');
    _deadline = c?.deadline;
    _signupStart = c?.signupStart;
    _signupEnd = c?.signupEnd;
  }

  @override
  void dispose() {
    for (final c in [
      _name,
      _organizer,
      _website,
      _category,
      _deadlineNote,
      _requirements,
      _deliverables,
      _milestones,
      _subMethod,
      _subTarget,
      _subContact,
      _subFee,
      _fmtTypes,
      _fmtSize,
      _fmtNaming,
      _tags,
      _notes,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty || _deadline == null) {
      appToast('比赛名称与官方截止为必填', error: true);
      return;
    }
    if (_signupStart != null &&
        _signupEnd != null &&
        _signupStart!.isAfter(_signupEnd!)) {
      appToast('报名开始不能晚于报名结束', error: true);
      return;
    }
    final c =
        widget.existing?.copyWith() ??
        Competition(id: '', name: '', deadline: today());
    c.name = _name.text.trim();
    c.deadline = _deadline!;
    c.category = _category.text.trim();
    if (_directions.isEmpty) {
      c.extra.remove('directions');
    } else {
      c.extra['directions'] = _directions.toList();
    }
    c.organizer = _organizer.text.trim();
    c.website = _website.text.trim();
    c.signupStart = _signupStart;
    c.signupEnd = _signupEnd;
    c.deadlineNote = _deadlineNote.text.trim();
    c.requirements = _requirements.text.trim();
    c.deliverables = [
      for (final l in _deliverables.text.split('\n'))
        if (l.trim().isNotEmpty) l.trim(),
    ];
    try {
      c.milestones = parseMilestoneLines(_milestones.text);
    } on ValidationError catch (e) {
      appToast(e.message, error: true);
      return;
    }
    final sizeText = _fmtSize.text.trim();
    final size = num.tryParse(sizeText);
    if (sizeText.isNotEmpty && (size == null || !size.isFinite || size < 0)) {
      appToast('文件大小上限须为非负数', error: true);
      return;
    }
    c.submission = {
      ...c.submission,
      'method': _subMethod.text.trim(),
      'target': _subTarget.text.trim(),
      'contact': _subContact.text.trim(),
      'fee': _subFee.text.trim(),
    };
    c.format = {
      ...c.format,
      'file_types': [
        for (final t in _fmtTypes.text.split(','))
          if (t.trim().isNotEmpty) t.trim(),
      ],
      'max_size_mb': size,
      'naming': _fmtNaming.text.trim(),
    };
    c.tags = [
      for (final t in _tags.text.split(','))
        if (t.trim().isNotEmpty) t.trim(),
    ];
    c.notes = _notes.text.trim();
    if (widget.existing == null) {
      c.id = newRecordId('c');
      c.source = 'manual';
    }
    try {
      await ref.read(libraryProvider.notifier).saveComp(c);
    } catch (e) {
      if (mounted) appToast('保存未完成：$e', error: true);
      return;
    }
    appToast('已保存「${c.name}」');
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    return Dialog(
      backgroundColor: p.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: p.hairline),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 620),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 16, 0),
              child: Row(
                children: [
                  Text(
                    widget.existing == null ? '＋ 添加比赛' : '✏️ 编辑比赛',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: p.primary,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close, size: 20, color: p.muted),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label(p, '比赛名称 *'),
                    TextField(
                      controller: _name,
                      style: TextStyle(fontSize: 13.5, color: p.text),
                      decoration: lInputDeco(p, '如：2026 中国包装创意设计大赛'),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: _date(
                            p,
                            '官方截止 *',
                            _deadline,
                            (d) => setState(() => _deadline = d),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _textField(
                            p,
                            '类别',
                            _category,
                            hint: '视觉传达 / 工业设计…',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '按官网日期填写，提前 7 天预警。',
                      style: TextStyle(color: p.muted, fontSize: 12),
                    ),
                    const SizedBox(height: 10),
                    DirectionPicker(
                      selected: _directions,
                      onChanged: (v) => setState(() => _directions = v),
                    ),
                    const SizedBox(height: 12),
                    _textField(p, '主办方', _organizer),
                    const SizedBox(height: 12),
                    _textField(p, '官网链接', _website, hint: 'https://…'),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: _date(
                            p,
                            '报名开始',
                            _signupStart,
                            (d) => setState(() => _signupStart = d),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _date(
                            p,
                            '报名结束',
                            _signupEnd,
                            (d) => setState(() => _signupEnd = d),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _label(p, '作品要求'),
                    TextField(
                      controller: _requirements,
                      maxLines: 3,
                      style: TextStyle(fontSize: 13, color: p.text),
                      decoration: lInputDeco(p, ''),
                    ),
                    const SizedBox(height: 12),
                    _label(p, '交付物（每行一个）'),
                    TextField(
                      controller: _deliverables,
                      maxLines: 2,
                      style: TextStyle(fontSize: 13, color: p.text),
                      decoration: lInputDeco(p, '展板 JPG 1920×1080 ×1'),
                    ),
                    const SizedBox(height: 12),
                    _label(p, '里程碑（每行「名称:日期」）'),
                    TextField(
                      controller: _milestones,
                      maxLines: 2,
                      style: TextStyle(fontSize: 13, color: p.text),
                      decoration: lInputDeco(p, '校内初评:2026-11-01'),
                    ),
                    const SizedBox(height: 12),
                    _section(p, '📮 投稿方式'),
                    _textField(p, '方式', _subMethod),
                    const SizedBox(height: 8),
                    _textField(p, '入口', _subTarget),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(child: _textField(p, '联系', _subContact)),
                        const SizedBox(width: 12),
                        Expanded(child: _textField(p, '费用', _subFee)),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _section(p, '📐 格式'),
                    Row(
                      children: [
                        Expanded(child: _textField(p, '类型（逗号分隔）', _fmtTypes)),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _textField(p, '上限 MB', _fmtSize, number: true),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    _textField(p, '命名规则', _fmtNaming),
                    const SizedBox(height: 12),
                    _textField(p, '标签（逗号分隔）', _tags),
                    const SizedBox(height: 12),
                    _textField(p, '截止说明', _deadlineNote, hint: '官网注明的具体时间、时区等'),
                    const SizedBox(height: 12),
                    _label(p, '备注'),
                    TextField(
                      controller: _notes,
                      maxLines: 2,
                      style: TextStyle(fontSize: 13, color: p.text),
                      decoration: lInputDeco(p, ''),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 18),
              child: Row(
                children: [
                  const Spacer(),
                  LButton(label: '取消', onPressed: () => Navigator.pop(context)),
                  const SizedBox(width: 10),
                  LButton(
                    label: '保存',
                    kind: LBtnKind.primary,
                    onPressed: _save,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _label(LegacyPalette p, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: p.text,
        ),
      ),
    );
  }

  Widget _section(LegacyPalette p, String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 14, 0, 6),
      child: Row(
        children: [
          Container(
            width: 4,
            height: 13,
            decoration: BoxDecoration(
              color: p.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            title,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: p.text,
            ),
          ),
        ],
      ),
    );
  }

  Widget _textField(
    LegacyPalette p,
    String label,
    TextEditingController ctrl, {
    bool number = false,
    String hint = '',
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _label(p, label),
        TextField(
          controller: ctrl,
          keyboardType: number ? TextInputType.number : null,
          style: TextStyle(fontSize: 13.5, color: p.text),
          decoration: lInputDeco(p, hint),
        ),
      ],
    );
  }

  Widget _date(
    LegacyPalette p,
    String label,
    DateTime? value,
    ValueChanged<DateTime?> onPick,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _label(p, label),
        InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () async {
            final now = today();
            final picked = await showDatePicker(
              context: context,
              initialDate: value ?? now,
              firstDate: DateTime(
                value != null && value.year < now.year - 5
                    ? value.year
                    : now.year - 5,
              ),
              lastDate: DateTime(
                value != null && value.year > now.year + 10
                    ? value.year
                    : now.year + 10,
                12,
                31,
              ),
            );
            if (picked != null && mounted) onPick(picked);
          },
          child: Container(
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: p.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: p.hairline),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    value == null ? '年 / 月 / 日' : dateIso(value)!,
                    style: value == null
                        ? TextStyle(
                            fontSize: 13,
                            color: p.muted.withValues(alpha: 0.7),
                          )
                        : lMono(13, color: p.text),
                  ),
                ),
                Icon(Icons.calendar_today, size: 14, color: p.muted),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
