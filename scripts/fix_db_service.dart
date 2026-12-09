with open('lib/services/database_service.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# Comment out the salvarUltimoDestino call
old_line = '          ConfigServidorMobile.salvarUltimoDestino(d.host, d.port);'
new_line = '          // ConfigServidorMobile.salvarUltimoDestino(d.host, d.port);'

if old_line in content:
    content = content.replace(old_line, new_line)
    print('OK: database_service fixed')
else:
    print('NOT FOUND: old_line')

# Write back
with open('lib/services/database_service.dart', 'w', encoding='utf-8') as f:
    f.write(content)

print('OK: database_service updated')
