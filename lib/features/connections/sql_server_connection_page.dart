import 'package:material_ui/material_ui.dart';

import '../../shared/widgets/copyable_error_panel.dart';

import '../../data/models/sql_server_connection_profile.dart';
import '../../data/services/sql_server_connection_profile_repository.dart';
import '../../data/services/sql_server_password_vault.dart';
import '../../data/services/sql_server_connection_service.dart';
import '../../data/storage/app_storage.dart';

class SqlServerConnectionPage extends StatefulWidget {
  const SqlServerConnectionPage({
    required this.service,
    required this.onConnectionChanged,
    required this.onProfilesChanged,
    required this.onSelectedProfileChanged,
    required this.onConnectionBusyChanged,
    required this.onConnectionError,
    super.key,
  });

  final SqlServerConnectionService service;
  final ValueChanged<bool> onConnectionChanged;
  final ValueChanged<List<SqlServerConnectionProfile>> onProfilesChanged;
  final ValueChanged<String?> onSelectedProfileChanged;
  final ValueChanged<bool> onConnectionBusyChanged;
  final ValueChanged<String> onConnectionError;

  @override
  SqlServerConnectionPageState createState() => SqlServerConnectionPageState();
}

class SqlServerConnectionPageState extends State<SqlServerConnectionPage> {
  static const _lastSuccessfulProfileKey =
      'connections.last_successful_profile_id';

  List<SqlServerConnectionProfile> get profiles => List.unmodifiable(_profiles);
  String? get selectedProfileId => _selectedProfileId;

  Future<void> connect() async {
    if (_isBusy || _selectedProfileId == null) return;
    if (_authentication == SqlServerAuthentication.sqlServer &&
        _passwordController.text.isEmpty) {
      widget.onConnectionError(
        'Для этого профиля не сохранён пароль. Откройте настройки подключения и введите пароль SQL Server.',
      );
      return;
    }
    await _testConnection();
  }

  Future<void> selectProfileById(String id) async {
    final matches = _profiles.where((profile) => profile.id == id);
    if (matches.isEmpty) return;
    await _selectProfile(matches.first, updateState: true);
  }

  final _formKey = GlobalKey<FormState>();
  final _profileRepository = SqlServerConnectionProfileRepository();
  final _passwordVault = SqlServerPasswordVault();

  final _nameController = TextEditingController(text: 'Основное подключение');
  final _serverController = TextEditingController();
  final _portController = TextEditingController();
  final _databaseController = TextEditingController();
  final _driverController =
      TextEditingController(text: 'ODBC Driver 18 for SQL Server');
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();

  List<SqlServerConnectionProfile> _profiles = [];
  String? _selectedProfileId;
  SqlServerAuthentication _authentication = SqlServerAuthentication.windows;
  bool _encrypt = true;
  bool _trustServerCertificate = true;
  bool _hidePassword = true;
  bool _rememberPassword = false;
  bool _isBusy = false;
  bool _isLoadingProfiles = true;
  String? _error;
  String? _storageError;
  SqlServerConnectionInfo? _connectionInfo;

  @override
  void initState() {
    super.initState();
    _loadProfiles();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _serverController.dispose();
    _portController.dispose();
    _databaseController.dispose();
    _driverController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _loadProfiles() async {
    try {
      final profiles = await _profileRepository.loadAll();
      final lastProfileId =
          await AppStorage.readString(_lastSuccessfulProfileKey);
      if (!mounted) return;
      setState(() {
        _profiles = profiles;
        _isLoadingProfiles = false;
        _storageError = null;
      });
      widget.onProfilesChanged(_profiles);
      if (profiles.isNotEmpty) {
        final lastProfile = profiles.where(
          (profile) => profile.id == lastProfileId,
        );
        final profileToSelect =
            lastProfile.isNotEmpty ? lastProfile.first : profiles.first;
        await _selectProfile(profileToSelect, updateState: true);
        if (!mounted) return;

        // Windows Authentication needs no stored secret. For SQL Server
        // Authentication, auto-connect only when a password is available.
        final canAutoConnect =
            _authentication == SqlServerAuthentication.windows ||
                _passwordController.text.isNotEmpty;
        if (canAutoConnect) {
          await _testConnection();
        }
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isLoadingProfiles = false;
        _storageError = _formatError(error);
      });
    }
  }

  SqlServerConnectionProfile _profileFromForm({String? id}) {
    final portText = _portController.text.trim();
    return SqlServerConnectionProfile(
      id: id ?? '',
      name: _nameController.text.trim(),
      server: _serverController.text.trim(),
      port: portText.isEmpty ? null : int.parse(portText),
      database: _databaseController.text.trim().isEmpty
          ? null
          : _databaseController.text.trim(),
      driver: _driverController.text.trim(),
      authentication: _authentication,
      username: _authentication == SqlServerAuthentication.sqlServer
          ? _usernameController.text.trim()
          : null,
      encrypt: _encrypt,
      trustServerCertificate: _trustServerCertificate,
    );
  }

  Future<void> _selectProfile(
    SqlServerConnectionProfile profile, {
    bool updateState = false,
  }) async {
    if (_connectionInfo != null && _selectedProfileId != profile.id) {
      try {
        await widget.service.disconnect();
      } catch (error) {
        if (mounted) {
          setState(
            () => _error =
                'Не удалось переключить профиль: ${_formatError(error)}',
          );
        }
        return;
      }
      if (!mounted) return;
      setState(() => _connectionInfo = null);
      widget.onConnectionChanged(false);
    }

    void apply() {
      _selectedProfileId = profile.id;
      _nameController.text = profile.name;
      _serverController.text = profile.server;
      _portController.text = profile.port?.toString() ?? '';
      _databaseController.text = profile.database ?? '';
      _driverController.text = profile.driver;
      _authentication = profile.authentication;
      _usernameController.text = profile.username ?? '';
      _passwordController.clear();
      _rememberPassword = false;
      _encrypt = profile.encrypt;
      _trustServerCertificate = profile.trustServerCertificate;
      _error = null;
    }

    if (updateState && mounted) {
      setState(apply);
    } else {
      apply();
    }

    widget.onSelectedProfileChanged(profile.id);
    if (profile.authentication == SqlServerAuthentication.sqlServer) {
      try {
        final savedPassword = await _passwordVault.readPassword(profile.id);
        if (!mounted || _selectedProfileId != profile.id) return;
        setState(() {
          _passwordController.text = savedPassword ?? '';
          _rememberPassword = savedPassword != null;
        });
      } catch (error) {
        if (!mounted || _selectedProfileId != profile.id) return;
        setState(() {
          _storageError =
              'Не удалось прочитать сохранённый пароль: ${_formatError(error)}';
        });
      }
    }
  }

  void _newProfile() {
    widget.onSelectedProfileChanged(null);
    setState(() {
      _selectedProfileId = null;
      _nameController.text = 'Новое подключение';
      _serverController.clear();
      _portController.clear();
      _databaseController.clear();
      _driverController.text = 'ODBC Driver 18 for SQL Server';
      _usernameController.clear();
      _passwordController.clear();
      _rememberPassword = false;
      _authentication = SqlServerAuthentication.windows;
      _encrypt = true;
      _trustServerCertificate = true;
      _connectionInfo = null;
      _error = null;
      _storageError = null;
    });
  }

  Future<void> _saveProfile() async {
    if (!_formKey.currentState!.validate()) return;

    final id =
        _selectedProfileId ?? DateTime.now().microsecondsSinceEpoch.toString();
    final profile = _profileFromForm(id: id);
    final updated = [..._profiles];
    final index = updated.indexWhere((item) => item.id == id);

    if (index >= 0) {
      updated[index] = profile;
    } else {
      updated.add(profile);
    }

    try {
      await _profileRepository.saveAll(updated);
      if (profile.authentication == SqlServerAuthentication.sqlServer) {
        if (_rememberPassword && _passwordController.text.isNotEmpty) {
          await _passwordVault.savePassword(id, _passwordController.text);
        } else {
          await _passwordVault.deletePassword(id);
        }
      } else {
        await _passwordVault.deletePassword(id);
      }
      if (!mounted) return;
      setState(() {
        _profiles = updated;
        _selectedProfileId = id;
        _storageError = null;
      });
      widget.onProfilesChanged(_profiles);
      widget.onSelectedProfileChanged(id);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Профиль подключения сохранён.')),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _storageError = _formatError(error));
    }
  }

  Future<void> _deleteSelectedProfile() async {
    final id = _selectedProfileId;
    if (id == null) return;

    final matches = _profiles.where((item) => item.id == id);
    if (matches.isEmpty) return;
    final profile = matches.first;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Удалить профиль?'),
        content:
            Text('Профиль «${profile.name}» будет удалён с этого компьютера.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final updated = _profiles.where((item) => item.id != id).toList();
    try {
      await _passwordVault.deletePassword(id);
      await _profileRepository.saveAll(updated);
      if (!mounted) return;
      setState(() {
        _profiles = updated;
        _selectedProfileId = null;
        _passwordController.clear();
        _rememberPassword = false;
        _storageError = null;
        _nameController.text = 'Новое подключение';
        _serverController.clear();
        _portController.clear();
        _databaseController.clear();
        _usernameController.clear();
        _authentication = SqlServerAuthentication.windows;
        _encrypt = true;
        _trustServerCertificate = true;
      });
      widget.onProfilesChanged(_profiles);
      widget.onSelectedProfileChanged(null);
    } catch (error) {
      if (!mounted) return;
      setState(() => _storageError = _formatError(error));
    }
  }

  Future<void> _testConnection() async {
    if (!_formKey.currentState!.validate()) return;

    if (_authentication == SqlServerAuthentication.sqlServer &&
        _passwordController.text.isEmpty) {
      setState(() => _error = 'Введите пароль SQL Server.');
      return;
    }

    final portText = _portController.text.trim();
    final port = portText.isEmpty ? null : int.tryParse(portText);
    if (portText.isNotEmpty && (port == null || port < 1 || port > 65535)) {
      setState(() => _error = 'Порт должен быть числом от 1 до 65535.');
      return;
    }

    final profile = _profileFromForm();
    setState(() {
      _isBusy = true;
      _error = null;
      _connectionInfo = null;
    });
    widget.onConnectionBusyChanged(true);

    try {
      final password = _authentication == SqlServerAuthentication.sqlServer
          ? _passwordController.text
          : null;
      final info = await widget.service.connect(profile, password: password);
      final selectedId = _selectedProfileId;
      if (selectedId != null) {
        try {
          await AppStorage.writeString(
            _lastSuccessfulProfileKey,
            selectedId,
          );
        } catch (storageError) {
          if (mounted) {
            setState(() {
              _storageError =
                  'Подключение работает, но последний профиль не удалось сохранить: '
                  '${_formatError(storageError)}';
            });
          }
        }
      }
      if (selectedId != null) {
        try {
          if (_authentication == SqlServerAuthentication.sqlServer &&
              _rememberPassword &&
              password != null &&
              password.isNotEmpty) {
            await _passwordVault.savePassword(selectedId, password);
          } else {
            await _passwordVault.deletePassword(selectedId);
          }
          if (mounted) setState(() => _storageError = null);
        } catch (storageError) {
          if (mounted) {
            setState(() {
              _storageError =
                  'Подключение работает, но защищённое хранилище не обновлено: '
                  '${_formatError(storageError)}';
            });
          }
        }
      }
      if (!mounted) return;
      setState(() => _connectionInfo = info);
      widget.onConnectionChanged(true);
    } catch (error) {
      if (!mounted) return;
      final message = _formatError(error);
      setState(() => _error = message);
      widget.onConnectionChanged(false);
      widget.onConnectionError(message);
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
        widget.onConnectionBusyChanged(false);
      }
    }
  }

  Future<void> _disconnect() async {
    setState(() {
      _isBusy = true;
      _error = null;
    });
    try {
      await widget.service.disconnect();
      if (!mounted) return;
      setState(() => _connectionInfo = null);
      widget.onConnectionChanged(false);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _connectionInfo = null;
        _error = _formatError(error);
      });
      widget.onConnectionChanged(false);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  String _formatError(Object error) {
    final message = error.toString();
    return message.startsWith('Exception: ')
        ? message.substring('Exception: '.length)
        : message;
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 980),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Параметры подключения',
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 6),
              Text(
                'Подключение выполняется напрямую через Microsoft ODBC Driver for SQL Server.',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 20),
              _buildSavedProfilesCard(),
              const SizedBox(height: 14),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _sectionTitle(context, 'Профиль'),
                        const SizedBox(height: 14),
                        _field(
                          controller: _nameController,
                          label: 'Название подключения',
                          validator: _required,
                        ),
                        const SizedBox(height: 22),
                        _sectionTitle(context, 'Сервер SQL Server'),
                        const SizedBox(height: 14),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 3,
                              child: _field(
                                controller: _serverController,
                                label: 'Сервер или экземпляр',
                                hint:
                                    r'Например: SERVER01 или SERVER01\SQLEXPRESS',
                                validator: _required,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: _field(
                                controller: _portController,
                                label: 'Порт',
                                hint: '1433',
                                keyboardType: TextInputType.number,
                                validator: (value) {
                                  if (value == null || value.trim().isEmpty) {
                                    return null;
                                  }
                                  final port = int.tryParse(value.trim());
                                  if (port == null ||
                                      port < 1 ||
                                      port > 65535) {
                                    return '1–65535';
                                  }
                                  return null;
                                },
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        _field(
                          controller: _databaseController,
                          label: 'База данных по умолчанию',
                          hint: 'Необязательно',
                        ),
                        const SizedBox(height: 22),
                        _sectionTitle(context, 'Аутентификация'),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 12,
                          runSpacing: 8,
                          children: [
                            ChoiceChip(
                              label: const Text('Проверка Windows'),
                              selected: _authentication ==
                                  SqlServerAuthentication.windows,
                              onSelected: (_) => setState(() {
                                _authentication =
                                    SqlServerAuthentication.windows;
                              }),
                            ),
                            ChoiceChip(
                              label: const Text('Проверка SQL Server'),
                              selected: _authentication ==
                                  SqlServerAuthentication.sqlServer,
                              onSelected: (_) => setState(() {
                                _authentication =
                                    SqlServerAuthentication.sqlServer;
                              }),
                            ),
                          ],
                        ),
                        if (_authentication ==
                            SqlServerAuthentication.sqlServer) ...[
                          const SizedBox(height: 14),
                          Row(
                            children: [
                              Expanded(
                                child: _field(
                                  controller: _usernameController,
                                  label: 'Логин',
                                  validator: _required,
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: TextFormField(
                                  controller: _passwordController,
                                  obscureText: _hidePassword,
                                  decoration: InputDecoration(
                                    labelText: 'Пароль',
                                    border: const OutlineInputBorder(),
                                    suffixIcon: IconButton(
                                      tooltip: _hidePassword
                                          ? 'Показать пароль'
                                          : 'Скрыть пароль',
                                      onPressed: () => setState(() {
                                        _hidePassword = !_hidePassword;
                                      }),
                                      icon: Icon(
                                        _hidePassword
                                            ? Icons.visibility_outlined
                                            : Icons.visibility_off_outlined,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            value: _rememberPassword,
                            onChanged: (value) async {
                              final shouldRemember = value ?? false;
                              setState(() {
                                _rememberPassword = shouldRemember;
                              });
                              final profileId = _selectedProfileId;
                              if (!shouldRemember && profileId != null) {
                                try {
                                  await _passwordVault
                                      .deletePassword(profileId);
                                  if (mounted) {
                                    setState(() => _storageError = null);
                                  }
                                } catch (error) {
                                  if (mounted) {
                                    setState(() {
                                      _storageError =
                                          'Не удалось удалить сохранённый пароль: '
                                          '${_formatError(error)}';
                                    });
                                  }
                                }
                              }
                            },
                            title: const Text(
                              'Запомнить пароль для этого профиля',
                            ),
                            subtitle: const Text(
                              'Пароль хранится отдельно от JSON. Сначала сохраните профиль, затем подключитесь с введённым паролем.',
                            ),
                            controlAffinity: ListTileControlAffinity.leading,
                          ),
                        ],
                        const SizedBox(height: 22),
                        _sectionTitle(context, 'Драйвер и шифрование'),
                        const SizedBox(height: 14),
                        _field(
                          controller: _driverController,
                          label: 'Имя ODBC-драйвера',
                          hint: 'ODBC Driver 18 for SQL Server',
                          validator: _required,
                        ),
                        const SizedBox(height: 8),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          value: _encrypt,
                          onChanged: (value) => setState(() {
                            _encrypt = value ?? true;
                          }),
                          title: const Text('Использовать шифрование'),
                          controlAffinity: ListTileControlAffinity.leading,
                        ),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          value: _trustServerCertificate,
                          onChanged: (value) => setState(() {
                            _trustServerCertificate = value ?? false;
                          }),
                          title: const Text('Доверять сертификату сервера'),
                          subtitle: const Text(
                            'Отключает проверку цепочки сертификата. Для рабочей среды предпочтителен корректный сертификат SQL Server.',
                          ),
                          controlAffinity: ListTileControlAffinity.leading,
                        ),
                        const SizedBox(height: 18),
                        Wrap(
                          spacing: 12,
                          runSpacing: 10,
                          children: [
                            FilledButton.icon(
                              onPressed: _isBusy ? null : _testConnection,
                              icon: _isBusy
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.link),
                              label: Text(
                                _isBusy
                                    ? 'Подключение...'
                                    : 'Проверить и подключиться',
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: _isBusy || _connectionInfo == null
                                  ? null
                                  : _disconnect,
                              icon: const Icon(Icons.link_off),
                              label: const Text('Отключиться'),
                            ),
                            OutlinedButton.icon(
                              onPressed: _isBusy ? null : _saveProfile,
                              icon: const Icon(Icons.save_outlined),
                              label: const Text('Сохранить профиль'),
                            ),
                          ],
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 18),
                          CopyableErrorPanel(
                            title: 'Не удалось подключиться',
                            message: _error!,
                          ),
                        ],
                        if (_connectionInfo != null) ...[
                          const SizedBox(height: 18),
                          _StatusPanel(
                            icon: Icons.check_circle_outline,
                            color: const Color(0xFF12B76A),
                            title: 'Подключение установлено',
                            message: 'Сервер: ${_connectionInfo!.serverName}\n'
                                'База данных: ${_connectionInfo!.databaseName}\n'
                                'Учетная запись: ${_connectionInfo!.loginName}',
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Параметры профиля хранятся отдельно от пароля. Если включено запоминание, пароль сохраняется в защищённом хранилище Windows, а не в JSON.',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  fontSize: 12,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSavedProfilesCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Сохранённые подключения',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                IconButton(
                  tooltip: 'Создать новый профиль',
                  onPressed: _isBusy ? null : _newProfile,
                  icon: const Icon(Icons.add),
                ),
                if (_selectedProfileId != null)
                  IconButton(
                    tooltip: 'Удалить выбранный профиль',
                    onPressed: _isBusy ? null : _deleteSelectedProfile,
                    icon: const Icon(Icons.delete_outline),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            if (_isLoadingProfiles)
              const LinearProgressIndicator()
            else if (_profiles.isEmpty)
              Text(
                'Пока нет сохранённых профилей. Заполните параметры и нажмите «Сохранить профиль».',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              )
            else
              DropdownButtonFormField<String>(
                initialValue: _selectedProfileId,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Выберите профиль',
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final profile in _profiles)
                    DropdownMenuItem(
                      value: profile.id,
                      child: Text(
                        '${profile.name}  ·  ${profile.server}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (id) async {
                  if (id == null) return;
                  final profile = _profiles.firstWhere((item) => item.id == id);
                  await _selectProfile(profile, updateState: true);
                },
              ),
            if (_storageError != null) ...[
              const SizedBox(height: 10),
              CopyableErrorPanel(
                title: 'Ошибка хранения профилей',
                message: _storageError!,
                compact: true,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(BuildContext context, String title) {
    return Text(
      title,
      style: Theme.of(context).textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    String? hint,
    String? Function(String?)? validator,
    TextInputType? keyboardType,
  }) {
    return TextFormField(
      controller: controller,
      keyboardType: keyboardType,
      validator: validator,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        border: const OutlineInputBorder(),
      ),
    );
  }

  String? _required(String? value) {
    if (value == null || value.trim().isEmpty) return 'Обязательное поле';
    return null;
  }
}

class _StatusPanel extends StatelessWidget {
  const _StatusPanel({
    required this.icon,
    required this.color,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                SelectableText(message, style: const TextStyle(height: 1.45)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
