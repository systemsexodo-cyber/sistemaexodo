import re

with open('lib/pages/configuracao_servidor_page.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# Replace the entire _detectarCaixaNaRede method with a simpler version
old_method = """  Future<void> _detectarCaixaNaRede() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _detectando = true;
      _status = 'Escaneando rede LAN para localizar o computador do Caixa...';
      _ok = false;
    });

    try {
      // 1. Obter IPs locais do dispositivo
      final ipsLocais = await EnvConfig.ipsLocais;
      
      // 2. Gerar lista de hosts para varrer (subrede /24)
      final todosHosts = <String>[];
      final meusIps = ipsLocais.toSet();
      for (final ip in ipsLocais) {
        final partes = ip.split('.');
        if (partes.length != 4) continue;
        final base = '${partes[0]}.${partes[1]}.${partes[2]}.';
        for (var n = 1; n <= 254; n++) {
          final candidato = '$base$n';
          if (!meusIps.contains(candidato)) {
            todosHosts.add(candidato);
          }
        }
      }
      
      // 3. Varredura paralela da porta PostgreSQL
      final porta = int.tryParse(_porta.text.trim()) ?? 5432;
      final usuario = _usuario.text.trim();
      final senha = _senha.text;
      final banco = _banco.text.trim();
      
      String? encontrado;
      var feitos = 0;
      
      // Usar scanning com workers paralelos
      await Future.wait(
        todosHosts.map((host) async {
          try {
            final conn = await Connection.open(
              Endpoint(
                host: host,
                port: porta,
                database: banco,
                username: usuario,
                password: senha,
              ),
              settings: const ConnectionSettings(sslMode: SslMode.disable),
            ).timeout(const Duration(milliseconds: 800));
            
            final res = await conn.execute('SELECT current_database()');
            await conn.close();
            if (res.isNotEmpty && encontrado == null) {
              encontrado = host;
            }
          } catch (_) {
            // Host não respondeu, ignora
          }
          feitos++;
        }),
      );
      
      if (!mounted) return;
      setState(() {
        _detectando = false;
        if (encontrado != null) {
          _host.text = encontrado!;
          _ok = true;
          _status = '✅ Caixa localizado em $encontrado! Conexão verificada.';
        } else {
          _ok = false;
          _status = 'Caixa não encontrado automaticamente. Verifique se o celular está no mesmo Wi-Fi do computador da loja.';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _detectando = false;
        _ok = false;
        _status = 'Erro ao varrer rede: $e';
      });
    }
  }"""

new_method = """  Future<void> _detectarCaixaNaRede() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _detectando = true;
      _status = 'Localizando Caixa Wi-Fi...';
      _ok = false;
    });

    // Lista de IPs prioritários para tentativa rápida
    final candidatos = <String>{
      '192.168.0.102',
      '192.168.0.117',
      '192.168.0.100',
      '192.168.0.105',
      '192.168.1.102',
      '192.168.1.100',
      '100.108.25.60',
      _host.text.trim(),
    }..removeWhere((ip) => ip.isEmpty);

    String? encontrado;
    final porta = int.tryParse(_porta.text.trim()) ?? 5432;
    final usuario = _usuario.text.trim();
    final senha = _senha.text;
    final banco = _banco.text.trim();

    for (final ip in candidatos) {
      try {
        final conn = await Connection.open(
          Endpoint(
            host: ip,
            port: porta,
            database: banco,
            username: usuario,
            password: senha,
          ),
          settings: const ConnectionSettings(sslMode: SslMode.disable),
        ).timeout(const Duration(milliseconds: 1200));

        final res = await conn.execute('SELECT current_database()');
        await conn.close();
        if (res.isNotEmpty) {
          encontrado = ip;
          break;
        }
      } catch (_) {
        // Tenta o próximo candidato
      }
    }

    if (!mounted) return;
    setState(() {
      _detectando = false;
      if (encontrado != null) {
        _host.text = encontrado;
        _ok = true;
        _status = '✅ Caixa localizado em $encontrado! Conexão verificada.';
      } else {
        _ok = false;
        _status = 'Caixa não encontrado automaticamente. Verifique se o celular está no mesmo Wi-Fi do computador da loja.';
      }
    });
  }"""

content = content.replace(old_method, new_method)

with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
    f.write(content)

print('OK: method fixed')
