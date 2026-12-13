import 'package:flutter/material.dart';

import '../../../core/app_scope.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/async_view.dart';
import '../../../core/widgets/state_views.dart';
import '../../../l10n/generated/app_localizations.dart';

/// Administrators manage accounts (disable/enable) and the service catalog.
class AdminManageScreen extends StatelessWidget {
  const AdminManageScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.adminManageTitle),
          bottom: TabBar(
            isScrollable: true,
            tabs: [
              Tab(text: l10n.adminTabCustomers),
              Tab(text: l10n.adminTabTechnicians),
              Tab(text: l10n.adminTabAdmins),
              Tab(text: l10n.adminTabCatalog),
            ],
          ),
        ),
        body: const TabBarView(
          children: [
            _UsersTab(role: 'customer'),
            _UsersTab(role: 'technician'),
            _UsersTab(role: 'admin'),
            _CatalogTab(),
          ],
        ),
      ),
    );
  }
}

class _UsersTab extends StatelessWidget {
  const _UsersTab({required this.role});

  final String role;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scope = AppScope.of(context);
    return AsyncView<List<Map<String, dynamic>>>(
      load: () => scope.admin.users(role),
      refreshOn: scope.changes,
      builder: (context, users, reload) {
        if (users.isEmpty) {
          return Center(child: Text(l10n.adminNoUsers));
        }
        return RefreshIndicator(
          onRefresh: reload,
          child: ListView.separated(
            padding: const EdgeInsets.all(AppSpacing.md),
            itemCount: users.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, i) {
              final u = users[i];
              final disabled = u['disabled'] == true;
              return ListTile(
                title: Text('${u['name'] ?? ''}'),
                subtitle: Text(
                  '${u['email'] ?? ''}\n${u['phone'] ?? ''}',
                  textDirection: TextDirection.ltr,
                ),
                isThreeLine: true,
                // On = account active. Off disables it (asks first).
                trailing: role == 'admin'
                    ? null
                    : Semantics(
                        label: disabled
                            ? l10n.adminUserEnable
                            : l10n.adminUserDisable,
                        child: Switch(
                          value: !disabled,
                          onChanged: (on) => _set(context, u, !on, reload),
                        ),
                      ),
                leading: disabled
                    ? const Icon(Icons.block_rounded, color: AppColors.muted)
                    : const Icon(Icons.person_outline_rounded),
              );
            },
          ),
        );
      },
    );
  }

  Future<void> _set(
    BuildContext context,
    Map<String, dynamic> user,
    bool disabled,
    Future<void> Function() reload,
  ) async {
    final l10n = AppLocalizations.of(context);
    final scope = AppScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (disabled) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          content: Text(l10n.adminUserDisableConfirm),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.cancelButton),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.adminUserDisable),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      await scope.admin.setUserDisabled(
        user['id'] as String,
        disabled: disabled,
      );
      await reload();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(messageForError(l10n, e))));
    }
  }
}

class _CatalogTab extends StatefulWidget {
  const _CatalogTab();

  @override
  State<_CatalogTab> createState() => _CatalogTabState();
}

class _CatalogTabState extends State<_CatalogTab> {
  int _reloads = 0;

  void _refresh() => setState(() => _reloads++);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final lang = Localizations.localeOf(context).languageCode;
    final scope = AppScope.of(context);
    return AsyncView<Map<String, dynamic>>(
      key: ValueKey(_reloads),
      load: scope.admin.catalog,
      builder: (context, data, reload) {
        final cats = (data['categories'] as List<dynamic>)
            .cast<Map<String, dynamic>>();
        final services = (data['services'] as List<dynamic>)
            .cast<Map<String, dynamic>>();
        String name(Map<String, dynamic> m) =>
            '${(m['name'] as Map)[lang] ?? ''}';
        if (cats.isEmpty) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(l10n.adminCatalogEmpty),
                const SizedBox(height: AppSpacing.md),
                FilledButton(
                  onPressed: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    try {
                      await scope.admin.seedCatalog();
                      messenger.showSnackBar(
                        SnackBar(content: Text(l10n.adminCatalogSeeded)),
                      );
                      _refresh();
                    } catch (e) {
                      messenger.showSnackBar(
                        SnackBar(content: Text(messageForError(l10n, e))),
                      );
                    }
                  },
                  child: Text(l10n.adminCatalogSeed),
                ),
              ],
            ),
          );
        }
        return Scaffold(
          floatingActionButton: FloatingActionButton.extended(
            onPressed: () async {
              if (await _editCategory(context, null) == true) _refresh();
            },
            icon: const Icon(Icons.add),
            label: Text(l10n.adminAddCategory),
          ),
          body: ListView(
            padding: const EdgeInsets.only(bottom: 96),
            children: [
              for (final c in cats)
                ExpansionTile(
                  title: Text(
                    name(c),
                    style: TextStyle(
                      color: c['active'] == false ? AppColors.muted : null,
                    ),
                  ),
                  trailing: IconButton(
                    tooltip: l10n.adminEdit,
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () async {
                      if (await _editCategory(context, c) == true) _refresh();
                    },
                  ),
                  children: [
                    for (final s in services.where(
                      (s) => s['categoryId'] == c['id'],
                    ))
                      ListTile(
                        title: Text(
                          name(s),
                          style: TextStyle(
                            color: s['active'] == false
                                ? AppColors.muted
                                : null,
                          ),
                        ),
                        trailing: const Icon(Icons.edit_outlined, size: 20),
                        onTap: () async {
                          if (await _editService(
                                context,
                                c['id'] as String,
                                s,
                              ) ==
                              true) {
                            _refresh();
                          }
                        },
                      ),
                    ListTile(
                      leading: const Icon(Icons.add),
                      title: Text(l10n.adminAddService),
                      onTap: () async {
                        if (await _editService(
                              context,
                              c['id'] as String,
                              null,
                            ) ==
                            true) {
                          _refresh();
                        }
                      },
                    ),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }

  Future<bool?> _editCategory(BuildContext context, Map<String, dynamic>? c) =>
      showDialog<bool>(
        context: context,
        builder: (_) => _EditDialog(existing: c, isService: false),
      );

  Future<bool?> _editService(
    BuildContext context,
    String categoryId,
    Map<String, dynamic>? s,
  ) => showDialog<bool>(
    context: context,
    builder: (_) =>
        _EditDialog(existing: s, isService: true, categoryId: categoryId),
  );
}

class _EditDialog extends StatefulWidget {
  const _EditDialog({this.existing, required this.isService, this.categoryId});

  final Map<String, dynamic>? existing;
  final bool isService;
  final String? categoryId;

  @override
  State<_EditDialog> createState() => _EditDialogState();
}

class _EditDialogState extends State<_EditDialog> {
  final _formKey = GlobalKey<FormState>();
  late final _slug = TextEditingController(
    text: '${widget.existing?['slug'] ?? ''}',
  );
  late final _nameAr = TextEditingController(text: _text('name', 'ar'));
  late final _nameEn = TextEditingController(text: _text('name', 'en'));
  late final _descAr = TextEditingController(text: _text('description', 'ar'));
  late final _descEn = TextEditingController(text: _text('description', 'en'));
  late final _min = TextEditingController(text: _price('minMinor'));
  late final _max = TextEditingController(text: _price('maxMinor'));
  late bool _active = widget.existing?['active'] != false;
  bool _busy = false;
  String? _error;

  String _text(String key, String lang) =>
      '${((widget.existing?[key] as Map?)?[lang]) ?? ''}';

  String _price(String key) {
    final v = (widget.existing?['pricing'] as Map?)?[key];
    return v is int ? '${v ~/ 100}' : '';
  }

  @override
  void dispose() {
    for (final c in [_slug, _nameAr, _nameEn, _descAr, _descEn, _min, _max]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !(_formKey.currentState?.validate() ?? false)) return;
    final l10n = AppLocalizations.of(context);
    final admin = AppScope.of(context).admin;
    setState(() {
      _busy = true;
      _error = null;
    });
    final body = <String, dynamic>{
      'id': widget.existing?['id'],
      'slug': _slug.text.trim(),
      'name': {'ar': _nameAr.text, 'en': _nameEn.text},
      'description': {'ar': _descAr.text, 'en': _descEn.text},
      'active': _active,
    };
    try {
      if (widget.isService) {
        body['categoryId'] = widget.categoryId;
        body['minEgp'] = int.tryParse(_min.text.trim());
        body['maxEgp'] = int.tryParse(_max.text.trim());
        await admin.saveService(body);
      } else {
        body['iconKey'] = widget.existing?['iconKey'] ?? _slug.text.trim();
        body['sortOrder'] = widget.existing?['sortOrder'] ?? 99;
        await admin.saveCategory(body);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = messageForError(l10n, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    String? required(String? v) =>
        (v?.trim().isEmpty ?? true) ? l10n.errorValidation : null;
    return AlertDialog(
      title: Text(
        widget.isService ? l10n.adminAddService : l10n.adminAddCategory,
      ),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _slug,
                enabled: widget.existing == null,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(labelText: l10n.adminFieldSlug),
                validator: required,
              ),
              TextFormField(
                controller: _nameAr,
                decoration: InputDecoration(labelText: l10n.adminFieldNameAr),
                validator: required,
              ),
              TextFormField(
                controller: _nameEn,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(labelText: l10n.adminFieldNameEn),
                validator: required,
              ),
              TextFormField(
                controller: _descAr,
                decoration: InputDecoration(labelText: l10n.adminFieldDescAr),
                validator: required,
              ),
              TextFormField(
                controller: _descEn,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(labelText: l10n.adminFieldDescEn),
                validator: required,
              ),
              if (widget.isService) ...[
                TextFormField(
                  controller: _min,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: l10n.adminFieldMinEgp),
                ),
                TextFormField(
                  controller: _max,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: l10n.adminFieldMaxEgp),
                ),
              ],
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.adminFieldActive),
                value: _active,
                onChanged: (v) => setState(() => _active = v),
              ),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.cancelButton),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(l10n.saveButton),
        ),
      ],
    );
  }
}
