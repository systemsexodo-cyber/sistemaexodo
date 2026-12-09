with open('lib/pages/configuracao_servidor_page.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# Add nome campo after IP campo
old_after_ip = '''_campo(\n                controller: _host,\n                rotulo: 'IP do computador',\n                dica: '192.168.0.107',\n                teclado: TextInputType.text,\n              ),\n              const SizedBox(height: 14),'''

new_after_ip = '''_campo(\n                controller: _host,\n                rotulo: 'IP do computador',\n                dica: '192.168.0.107',\n                teclado: TextInputType.text,\n              ),\n              const SizedBox(height: 6),\n              _campo(\n                controller: _nomePcCtrl,\n                rotulo: 'Nome do computador',\n                dica: 'Ex.: PC-Caixa-1 ou CAIXA-PDV',\n                teclado: TextInputType.text,\n              ),\n              const SizedBox(height: 14),'''

if old_after_ip in content:
    content = content.replace(old_after_ip, new_after_ip)
    print('OK: nome widget added')
else:
    print('NOT FOUND: old_after_ip')

# Write back
with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
    f.write(content)

print('OK: widget addition complete')
