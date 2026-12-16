import 'package:material_ui/material_ui.dart';

import '../../data/models/sql_server_connection_profile.dart';
import '../../data/services/sql_server_connection_service.dart';

class SqlServerConnectionPage extends StatefulWidget {
  const SqlServerConnectionPage({
    required this.service,
    required this.onConnectionChanged,
    super.key,
  });

  final SqlServerConnectionService service;
  final ValueChanged<bool> onConnectionChanged;

  @override
  State<SqlServerConnectionPage> createState() =>
      _SqlServerConnectionPageState();
}

class _SqlServerConnectionPageState extends State<SqlServerConnectionPage> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController(text: 'Основное подключение');
  final _serverController = TextEditingController();
  final _portController = TextEditingController();
  final _databaseController = TextEditingController();
  final _driverController =
      TextEditingController(text: 'ODBC Driver 18 for SQL Server');
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();

  SqlServerAuthentication _authentication = SqlServerAuthentication.windows;
  bool _encrypt = true;
  bool _trustServerCertificate = true;
  bool _hidePassword = true;
  bool _isBusy = false;
  String? _error;
  SqlServerConnectionInfo? _connectionInfo;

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

  Future<void> _testConnection() async {
    if (!_formKey.currentState!.validate()) return;

    final portText = _portController.text.trim();
    final port = portText.isEmpty ? null : int.tryParse(portText);
    if (portText.isNotEmpty && port == null) {
      setState(() => _error = 'Порт должен быть целым числом.');
      return;
    }

    final profile = SqlServerConnectionProfile(
      name: _nameController.text.trim(),
      server: _serverController.text.trim(),
      port: port,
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

    setState(() {
      _isBusy = true;
      _error = null;
      _connectionInfo = null;
    });

    try {
      final info = await widget.service.connect(
        profile,
        password: _authentication == SqlServerAuthentication.sqlServer
            ? _passwordController.text
            : null,
      );
      if (!mounted) return;
      setState(() => _connectionInfo = info);
      widget.onConnectionChanged(true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _formatError(error));
      widget.onConnectionChanged(false);
    } finally {
      if (mounted) setState(() => _isBusy = false);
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
              const Text(
                'Подключение выполняется напрямую через Microsoft ODBC Driver for SQL Server.',
                style: TextStyle(color: Color(0xFF64748B)),
              ),
              const SizedBox(height: 20),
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
                                      onPressed: () => setState(
                                        () => _hidePassword = !_hidePassword,
                                      ),
                                      icon: Icon(
                                        _hidePassword
                                            ? Icons.visibility_outlined
                                            : Icons.visibility_off_outlined,
                                      ),
                                    ),
                                  ),
                                  validator: _required,
                                ),
                              ),
                            ],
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
                          onChanged: (value) =>
                              setState(() => _encrypt = value ?? true),
                          title: const Text('Использовать шифрование'),
                          controlAffinity: ListTileControlAffinity.leading,
                        ),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          value: _trustServerCertificate,
                          onChanged: (value) => setState(
                            () => _trustServerCertificate = value ?? false,
                          ),
                          title: const Text(
                            'Доверять сертификату сервера',
                          ),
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
                          ],
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 18),
                          _StatusPanel(
                            icon: Icons.error_outline,
                            color: const Color(0xFFB42318),
                            title: 'Не удалось подключиться',
                            message: _error!,
                          ),
                        ],
                        if (_connectionInfo != null) ...[
                          const SizedBox(height: 18),
                          _StatusPanel(
                            icon: Icons.check_circle_outline,
                            color: const Color(0xFF067647),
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
              const Text(
                'Пароль пока используется только в текущем сеансе и не сохраняется в профиле. Хранение учётных данных добавим отдельно с использованием защищённого хранилища Windows.',
                style: TextStyle(
                  color: Color(0xFF64748B),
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
    if (value == null || value.trim().isEmpty) {
      return 'Обязательное поле';
    }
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
                SelectableText(
                  message,
                  style: const TextStyle(height: 1.45),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
