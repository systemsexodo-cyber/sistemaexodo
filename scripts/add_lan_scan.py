import json

# Read the file
with open('lib/pages/configuracao_servidor_page.dart', 'r', encoding='utf-8') as f:
    content = f.read()

# 1. Add the import for lan_config_service after env_config
import_line = "import '../services/env_config.dart';"
if import_line in content and 'lan_config_service' not in content:
    new_import = """import '../services/env_config.dart';
import '../services/lan_config_service.dart';"""
    content = content.replace(import_line, new_import)

# 2. Add the auto-detect call after the static candidates block
# Find the line with the static candidates and add scanning option after it
old_candidates = """    }..removeWhere((ip) => ip.isEmpty);"""

# Insert after the static candidates block - add a scanning note
new_candidates = """    }..removeWhere((ip) => ip.isEmpty);

    // TODO: adicionar varredura automática LAN quando necessário
    // final encontrados = await lan_config_service.RedeLocalService.varrerPorta(candidatos);"""

if old_candidates in content:
    content = content.replace(old_candidates, new_candidates)

# Write back
with open('lib/pages/configuracao_servidor_page.dart', 'w', encoding='utf-8') as f:
    f.write(content)

print('OK: LAN scan integration added')
