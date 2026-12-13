"""Announce a planned restart of the site's service (pilot) to open pages.

While the pilot restarts, `/api/` does not answer, but Caddy still serves
`/catalog/`. Writing `catalog/service-restart.json` just before the restart lets
`portal/core/net.js` show « Redémarrage des services » instead of a false
« Connexion perdue ». The notice expires by itself (`seconds`): nothing needs
to clear it, and a stale file is ignored by the pages.
The catalog folder is public to readers: no secret here.
"""
import json
import os
from pathlib import Path
import time

NAME = 'service-restart.json'
SECONDS = 240
MESSAGES = {
    'collection-exclude': 'Les collections choisies ont été supprimées. SetupSurvie redémarre ses services pour en tenir compte.',
    'library-refresh': 'De nouveaux documents ont été ajoutés. SetupSurvie redémarre ses services pour les rendre disponibles.',
}


def path(data_dir):
    return Path(data_dir) / 'catalog' / NAME


def announce(data_dir, reason, seconds=SECONDS):
    """Publish the notice. Never blocks the restart: errors are ignored."""
    target = path(data_dir)
    value = {'reason': reason, 'message': MESSAGES.get(reason, 'SetupSurvie redémarre ses services.'),
             'written': time.time(), 'seconds': seconds}
    temporary = target.with_name(f'.{NAME}.{os.getpid()}.tmp')
    try:
        target.parent.mkdir(parents=True, exist_ok=True)
        temporary.write_text(json.dumps(value, ensure_ascii=False), encoding='utf-8')
        for attempt in range(5):
            try:
                os.replace(temporary, target)
                return True
            except PermissionError:
                # Windows refuses a replacement while a reader holds the file.
                time.sleep(.05 * (attempt + 1))
    except OSError:
        pass
    try:
        temporary.unlink(missing_ok=True)
    except OSError:
        pass
    return False
