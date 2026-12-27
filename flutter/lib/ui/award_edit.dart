/// 获奖新建/编辑：级别、等级、一作、关联比赛（联想）、凭证附件管理。
library;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models.dart';
import '../domain/rules.dart';
import '../state/providers.dart';
import 'certificate_viewer.dart';
import 'widgets.dart';

class AwardEditPage extends ConsumerStatefulWidget {
  const AwardEditPage({super.key, this.existing});
  final Award? existing;

  static Route<void> route({Award? existing}) =>
      MaterialPageRoute(builder: (_) => AwardEditPage(existing: existing));

  @override
  ConsumerState<AwardEditPage> createState() => _AwardEditPageState();
}

class _AwardEditPageState extends ConsumerState<AwardEditPage> {
  late final TextEditingController _name;
  late final TextEditingController _rank;
  late final TextEditingController _role;
  late final TextEditingController _competition;
  late final TextEditingController _notes;
  DateTime? _date;
  String _level = '校级';
  bool _first = false;

  final _formKey = GlobalKey<FormState>();
  String _initialSnapshot = '';
  bool _bypassPop = false;
  final _pending = <XFile>[];
  final _removed = <String>{};
  bool _writing = false;
  Future<void> _runWrite(Future<void> Function() task) async {
    if (_writing) return;
    setState(() => _writing = true);
    try {
      await task();
    } catch (e) {
      if (mounted) appToast('操作未完成，请核对记录和凭证：$e', error: true);
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  bool get _dirty =>
      _pending.isNotEmpty ||
      _removed.isNotEmpty ||
      _snapshot() != _initialSnapshot;

  String _snapshot() => [
    _name.text,
    _rank.text,
    _role.text,
    _competition.text,
    _notes.text,
    dateIso(_date),
    _level,
    _first ? '1' : '0',
  ].join('');

  void _onFieldChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    final a = widget.existing;
    _name = TextEditingController(text: a?.name ?? '');
    _rank = TextEditingController(text: a?.awardRank ?? '');
    _role = TextEditingController(text: a?.role ?? '');
    _competition = TextEditingController(text: a?.competition ?? '');
    _notes = TextEditingController(text: a?.notes ?? '');
    _date = a?.awardDate;
    _level = a?.level ?? '校级';
    _first = a?.isFirstAuthor ?? false;
    _initialSnapshot = _snapshot();
    for (final ctrl in [_name, _rank, _role, _competition, _notes]) {
      ctrl.addListener(_onFieldChanged);
    }
  }

  void _leave() {
    _bypassPop = true;
    setState(() {});
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _name.dispose();
    _rank.dispose();
    _role.dispose();
    _competition.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _attachCerts() async {
    const typeGroup = XTypeGroup(
      label: '图片/PDF',
      extensions: ['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'pdf'],
    );
    final files = await openFiles(acceptedTypeGroups: [typeGroup]);
    if (mounted && files.isNotEmpty) setState(() => _pending.addAll(files));
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate() || _name.text.trim().isEmpty) {
      appToast('奖项名称必填', error: true);
      return;
    }
    final repo = ref.read(repositoryProvider);
    final existing = widget.existing;
    final a =
        existing?.copyWith() ??
        Award(id: newRecordId('a'), name: _name.text.trim(), source: 'manual');
    if (existing != null &&
        repo.getAward(existing.id)?.updatedAt != existing.updatedAt) {
      showSnack(context, '记录已修改或删除，请重新打开', error: true);
      return;
    }
    a.name = _name.text.trim();
    a.level = _level;
    a.awardRank = _rank.text.trim();
    a.isFirstAuthor = _first;
    a.role = _role.text.trim();
    a.competition = _competition.text.trim();
    a.awardDate = _date;
    a.notes = _notes.text.trim();
    final names = a.certificateFiles
        .where((name) => !_removed.contains(name))
        .toList();
    for (final f in _pending) {
      names.add(await repo.certs.save(f.name, await f.readAsBytes()));
      if (!mounted) return;
    }
    if (existing != null &&
        repo.getAward(existing.id)?.updatedAt != existing.updatedAt) {
      throw StateError('记录已修改或删除，请重新打开');
    }
    a.certificateFiles = names;
    await ref.read(libraryProvider.notifier).saveAward(a);
    appToast('已保存「${a.name}」');
    if (mounted) _leave();
  }

  @override
  Widget build(BuildContext context) {
    final isNew = widget.existing == null;
    final current = widget.existing == null
        ? null
        : ref.watch(repositoryProvider).getAward(widget.existing!.id);
    final original = current?.certificateFiles ?? const <String>[];
    final certs = original.where((name) => !_removed.contains(name));
    final compNames = ref
        .watch(libraryProvider)
        .comps
        .map((c) => c.name)
        .toList();

    return PopScope(
      canPop: _bypassPop || !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || !_dirty || _bypassPop) return;
        final ok = await confirmDialog(
          context,
          '放弃修改？',
          '有未保存的修改，离开后将丢失。',
          okText: '放弃修改',
          danger: true,
        );
        if (ok == true && context.mounted) {
          _bypassPop = true;
          setState(() {});
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Row(
            children: [
              Text(isNew ? '添加获奖' : '编辑获奖'),
              if (_dirty &&
                  MediaQuery.sizeOf(context).width >=
                      360 * MediaQuery.textScalerOf(context).scale(1)) ...[
                const SizedBox(width: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.tertiaryContainer,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Text(
                    '有未保存修改',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ],
          ),
        ),
        bottomNavigationBar: SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(
            children: [
              OutlinedButton(
                onPressed: _writing ? null : _leave,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(88, 48),
                ),
                child: const Text('取消'),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _writing ? null : () => _runWrite(_save),
                  icon: const Icon(Icons.save_outlined),
                  label: const Text('保存'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                ),
              ),
            ],
          ),
        ),
        body: Form(
          key: _formKey,
          autovalidateMode: AutovalidateMode.onUserInteraction,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              TextFormField(
                controller: _name,
                decoration: const InputDecoration(
                  labelText: '奖项名称 *',
                  hintText: '例：全国大学生工业设计大赛',
                  border: OutlineInputBorder(),
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? '名称必填' : null,
              ),
              const SizedBox(height: 12),
              ResponsiveFieldPair(
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: _level,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: '级别',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final l in validAwardLevels)
                        DropdownMenuItem(value: l, child: Text(l)),
                    ],
                    onChanged: (v) => setState(() => _level = v ?? '校级'),
                  ),
                  TextFormField(
                    controller: _rank,
                    decoration: const InputDecoration(
                      labelText: '奖项等级',
                      hintText: '一等奖 / 金奖 / …',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ResponsiveFieldPair(
                children: [
                  _AwardDateField(
                    value: _date,
                    onPick: (d) => setState(() => _date = d),
                  ),
                  TextFormField(
                    controller: _role,
                    decoration: const InputDecoration(
                      labelText: '角色',
                      hintText: '一作 / 队长 / 参与…',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Autocomplete<String>(
                initialValue: TextEditingValue(text: _competition.text),
                optionsBuilder: (v) => v.text.isEmpty
                    ? const Iterable.empty()
                    : compNames.where((n) => n.contains(v.text)),
                onSelected: (s) => _competition.text = s,
                fieldViewBuilder: (ctx, ctrl, focus, onSubmit) => TextFormField(
                  controller: ctrl,
                  focusNode: focus,
                  onChanged: (v) => _competition.text = v,
                  decoration: const InputDecoration(
                    labelText: '关联比赛（自由文本，可联想）',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('第一作者 / 独立完成'),
                value: _first,
                onChanged: (v) => setState(() => _first = v),
              ),
              const SizedBox(height: 4),
              TextFormField(
                controller: _notes,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: '备注',
                  alignLabelWithHint: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Text('凭证', style: Theme.of(context).textTheme.titleMedium),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: _writing ? null : () => _runWrite(_attachCerts),
                    icon: const Icon(Icons.attach_file),
                    label: const Text('添加凭证'),
                  ),
                ],
              ),
              for (final file in _pending)
                ListTile(
                  title: Text(
                    file.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: const Text('保存后添加'),
                  trailing: IconButton(
                    tooltip: '取消添加',
                    icon: const Icon(Icons.close),
                    onPressed: _writing
                        ? null
                        : () => setState(() => _pending.remove(file)),
                  ),
                ),
              if (certs.isEmpty && _pending.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    '尚未添加凭证。支持图片与 PDF，原件保存在应用数据目录。',
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              else
                ...certs.map(
                  (f) => ListTile(
                    dense: true,
                    leading: const Icon(Icons.description_outlined),
                    title: Text(
                      f,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '查看',
                          icon: const Icon(Icons.open_in_new),
                          onPressed: () => Navigator.push(
                            context,
                            CertificateViewerPage.route(
                              awardId: widget.existing!.id,
                              initialIndex: original.indexOf(f),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '移除引用',
                          icon: const Icon(Icons.link_off),
                          onPressed: _writing
                              ? null
                              : () async {
                                  final ok = await confirmDialog(
                                    context,
                                    '移除凭证引用',
                                    '从该获奖记录移除「$f」？文件本体不会被删除。',
                                    okText: '移除',
                                  );
                                  if (ok == true && mounted) {
                                    setState(() => _removed.add(f));
                                  }
                                },
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AwardDateField extends StatelessWidget {
  const _AwardDateField({required this.value, required this.onPick});
  final DateTime? value;
  final ValueChanged<DateTime?> onPick;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InputDecorator(
      decoration: InputDecoration(
        labelText: '获奖日期',
        border: const OutlineInputBorder(),
        suffixIcon: value == null
            ? null
            : IconButton(
                icon: const Icon(Icons.close, size: 18),
                onPressed: () => onPick(null),
              ),
      ),
      child: InkWell(
        onTap: () async {
          final now = today();
          final picked = await showDatePicker(
            context: context,
            initialDate: value ?? now,
            firstDate: DateTime(
              value != null && value!.year < now.year - 30
                  ? value!.year
                  : now.year - 30,
            ),
            lastDate: DateTime(
              value != null && value!.year > now.year + 1
                  ? value!.year
                  : now.year + 1,
              12,
              31,
            ),
          );
          if (picked != null) onPick(picked);
        },
        child: Row(
          children: [
            Icon(Icons.calendar_today, size: 16, color: scheme.primary),
            const SizedBox(width: 8),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(value == null ? '选择日期' : dateIso(value)!),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
