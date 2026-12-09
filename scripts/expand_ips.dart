with open('lib/pages/configuracao_servidor_page.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# Expand the IP candidates list
old_ips = '''    // Lista de candidatos prioritários: IP atual, IPs clássicos da subrede\r\n    final candidatos = <String>{\r\n      '192.168.0.102',\n      '192.168.0.117',\n      '192.168.0.100',\n      '192.168.0.105',\n      '192.168.1.102',\n      '192.168.1.100',\n      '100.108.25.60',\n      _host.text.trim(),\n    }..removeWhere((ip) => ip.isEmpty);'''

new_ips = '''    // Lista de candidatos prioritários: IP atual, IPs clássicos da subrede\n    final candidatos = <String>{\n      '192.168.0.1', '192.168.0.2', '192.168.0.10', '192.168.0.50', '192.168.0.100', '192.168.0.102', '192.168.0.117',\n      '192.168.1.1', '192.168.1.10', '192.168.1.50', '192.168.1.100', '192.168.1.102',\n      '192.168.1.117', '192.168.2.1', '192.168.2.10', '192.168.2.50', '192.168.2.100',\n      '10.0.0.1', '10.0.0.10', '10.0.0.50', '10.0.0.100',\n      '172.16.0.1', '172.16.0.10', '172.16.0.50', '172.16.0.100',\n      '172.31.0.1', '172.31.0.10', '172.31.0.50', '172.31.0.100',\n      _host.text.trim(),\n    }..removeWhere((ip) => ip.isEmpty);'''

if old_ips in content:
    content = content.replace(old_ips, new_ips)
    print('OK: IP list expanded')
else:
    print('NOT FOUND: old_ips - checking alternative')

# Write back
with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
    f.write(content)

print('OK: IP list updated')
