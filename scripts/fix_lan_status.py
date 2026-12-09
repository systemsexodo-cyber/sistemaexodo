import json

with open('lib/pages/configuracao_servidor_page.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# Simpler: just add status after name display, replacing the exact match
old_text = """// Mostrar nome do computador quando descoberto
                if (_nomePc.isNotEmpty) ...[
                  Text(
                    'Este PC se chama: $_nomePc',
                    style: TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                  const SizedBox(height: 6),
],"""

new_text = """// Mostrar nome do computador quando descoberto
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
],"""

if old_text in content:
    content = content.replace(old_text, new_text)
    with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
        f.write(content)
    print('OK: status LAN adicionado')
else:
    print('Texto não encontrado - verifique o conteúdo')
    # Show what's around line 340
    lines = content.split('\n')
    for i, line in enumerate(lines[330:360], start=331):
        print(f"{i}: {line[:80]}")
