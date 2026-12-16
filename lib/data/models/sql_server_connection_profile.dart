enum SqlServerAuthentication {
  windows,
  sqlServer,
}

class SqlServerConnectionProfile {
  const SqlServerConnectionProfile({
    required this.name,
    required this.server,
    this.port,
    this.database,
    this.driver = 'ODBC Driver 18 for SQL Server',
    this.authentication = SqlServerAuthentication.windows,
    this.username,
    this.encrypt = true,
    this.trustServerCertificate = true,
    this.connectionTimeoutSeconds = 15,
  });

  final String name;
  final String server;
  final int? port;
  final String? database;
  final String driver;
  final SqlServerAuthentication authentication;
  final String? username;
  final bool encrypt;
  final bool trustServerCertificate;
  final int connectionTimeoutSeconds;

  String toConnectionString({String? password}) {
    final parts = <String>[
      'DRIVER={${_escapeDriver(driver)}}',
      'SERVER=${_serverAddress()}',
      if (database != null && database!.trim().isNotEmpty)
        'DATABASE=${_escapeValue(database!.trim())}',
      'Encrypt=${encrypt ? 'Yes' : 'No'}',
      'TrustServerCertificate=${trustServerCertificate ? 'Yes' : 'No'}',
      'Connection Timeout=$connectionTimeoutSeconds',
      if (authentication == SqlServerAuthentication.windows)
        'Trusted_Connection=Yes'
      else ...[
        'UID=${_escapeValue(username ?? '')}',
        'PWD=${_escapeValue(password ?? '')}',
      ],
    ];

    return '${parts.join(';')};';
  }

  String _serverAddress() {
    final host = server.trim();
    if (port == null) return _escapeValue(host);
    return '${_escapeValue(host)},$port';
  }

  static String _escapeDriver(String value) =>
      value.replaceAll('}', '}}');

  static String _escapeValue(String value) {
    if (value.contains(';') || value.contains('}') || value.startsWith(' ')) {
      return '{${value.replaceAll('}', '}}')}}';
    }
    return value;
  }
}
