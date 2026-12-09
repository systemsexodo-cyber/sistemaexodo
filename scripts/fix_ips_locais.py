import json

with open('lib/services/env_config.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# Add ipsLocais property after dbHostFallback
old_prop = """  static String get dbHostFallback => (env['DB_HOST_FALLBACK'] ?? '').trim();"""
new_prop = """  static String get dbHostFallback => (env['DB_HOST_FALLBACK'] ?? '').trim();

  /// IPs locais deste dispositivo (para varredura LAN automática).
  /// Retorna IPs não-loopback do Wi-Fi/4G ativos.
  static List<String> get ipsLocais {
    try {
      final list = <String>[];
      for (var iface in Platform.resolvedNetworks) {
        if (iface.addresses.isEmpty) continue;
        for (var addr in iface.addresses) {
          final a = addr.address;
          if (a.isLoopback || a.isLinkLocal) continue;
          if (!list.contains(a)) list.add(a);
        }
      }
      // Se não conseguiu obter da plataforma, tenta socket
      if (list.isEmpty) {
        final socket = RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
        final addr = socket.address;
        socket.close();
        if (addr.address.isNotLoopback && !list.contains(addr.address)) {
          list.add(addr.address);
        }
      }
      return list;
    } catch (_) {
      return <String>['192.168.1.1', '192.168.0.1', '10.0.0.1'];
    }
  }"""

if old_prop in content:
    content = content.replace(old_prop, new_prop)
    with open('lib/services/env_config.dart', 'w', encoding='utf-8') as f:
        f.write(content)
    print('OK: ipsLocais adicionado a EnvConfig')
else:
    print('NOT FOUND: old_prop not in content')
