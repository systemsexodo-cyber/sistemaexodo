import json

with open('lib/pages/configuracao_servidor_page.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# Replace the entire status block from _avisoStatus through the name and LAN status
old_block = """_avisoStatus(_status!, _ok),
                const SizedBox(height: 6),
                // Mostrar nome do computador quando descoberto
                if (_nomePc.isNotEmpty) ...[
                  Text(
                    'Este PC se chama: $_nomePc',
                    style: TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                  const SizedBox(height: 6),
                ],
                const SizedBox(height: 14),"""

new_block = """_avisoStatus(_status!, _ok),
                const SizedBox(height: 6),
                // Mostrar nome do computador quando descoberto
                if (_nomePc.isNotEmpty) ...[
                  Text(
                    'Este PC se chama: $_nomePc',
                    style: TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                  const SizedBox(height: 6),
                ],
                // Indicador de status da LAN
                if (_modo == ConfigServidorMobile.modoLan && _ok != true && !_detectando) ...[
                  Row(
                    children: [
                      Icon(
                        _ok ? Icons.wifi : Icons.wifi_off,
                        color: _ok ? Colors.green : Colors.orange,
                        size: 16,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _ok ? 'LAN ativa' : 'LAN sem resposta - usando nuvem',
                        style: TextStyle(color: _ok ? Colors.green : Colors.orange, fontSize: 11),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                ],
                const SizedBox(height: 14),"""

if old_block in content:
    content = content.replace(old_block, new_block)
    with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
        f.write(content)
    print('OK: status LAN aplicado')
else:
    print('Bloco năo encontrado - tentando alternativa')
    # Try just adding after the name section
    old_simple = """const SizedBox(height: 14),"""

new_simple = """// Indicador de status da LAN
                if (_modo == ConfigServidorMobile.modoLan && _ok != true && !_detectando) ...[
                  Row(
                    children: [
                      Icon(
                        _ok ? Icons.wifi : Icons.wifi_off,
                        color: _ok ? Colors.green : Colors.orange,
                        size: 16,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _ok ? 'LAN ativa' : 'LAN sem resposta - usando nuvem',
                        style: TextStyle(color: _ok ? Colors.green : Colors.orange, fontSize: 11),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                ],
                const SizedBox(height: 14),"""

if old_simple in content:
    content = content.replace(old_simple, new_simple)
    with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
        f.write(content)
    print('OK: status LAN aplicado (simples)')
else:
    print('Alternativa também năo encontrada')
