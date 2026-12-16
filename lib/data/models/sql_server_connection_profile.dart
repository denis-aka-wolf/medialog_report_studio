enum SqlServerAuthentication {
  windows,
  sqlServer,
}

class SqlServerConnectionProfile {
  const SqlServerConnectionProfile({
    this.id = '',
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

  /// Stable local identifier. It is not sent to SQL Server.
  final String id;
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

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'server': server,
        'port': port,
        'database': database,
        'driver': driver,
        'authentication': authentication.name,
        'username': username,
        'encrypt': encrypt,
        'trustServerCertificate': trustServerCertificate,
        'connectionTimeoutSeconds': connectionTimeoutSeconds,
      };

  factory SqlServerConnectionProfile.fromJson(Map<String, dynamic> json) {
    final authenticationName =
        json['authentication'] as String? ?? 'windows';
    final authentication = SqlServerAuthentication.values.firstWhere(
      (value) => value.name == authenticationName,
      orElse: () => SqlServerAuthentication.windows,
    );

    return SqlServerConnectionProfile(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      server: json['server'] as String? ?? '',
      port: (json['port'] as num?)?.toInt(),
      database: json['database'] as String?,
      driver: json['driver'] as String? ?? 'ODBC Driver 18 for SQL Server',
      authentication: authentication,
      username: json['username'] as String?,
      encrypt: json['encrypt'] as bool? ?? true,
      trustServerCertificate:
          json['trustServerCertificate'] as bool? ?? true,
      connectionTimeoutSeconds:
          (json['connectionTimeoutSeconds'] as num?)?.toInt() ?? 15,
    );
  }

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

  static String _escapeDriver(String value) => value.replaceAll('}', '}}');

  static String _escapeValue(String value) {
    if (value.contains(';') || value.contains('}') || value.startsWith(' ')) {
      return '{${value.replaceAll('}', '}}')}}';
    }
    return value;
  }
}
