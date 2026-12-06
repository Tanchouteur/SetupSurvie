"""Prepare a stable, opt-out Windows login launcher with real tool locations."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
import setup
from delivery_paths import destination
from pilot import durable


DOCKER_DESKTOP_FILES=('resources/com.docker.backend.exe','resources/componentsVersion.json','resources/bin/docker.exe')


def docker_desktop_complete(desktop):
    """Same rule as Test-SurvieDockerDesktopComplete: a moved folder keeps only its locked files."""
    desktop=Path(desktop)
    return desktop.is_file() and all((desktop.parent/relative).is_file() for relative in DOCKER_DESKTOP_FILES)


def prepare(app,config,*,python=None,find=shutil.which,preserve_preferences=False):
    if config['target']!='windows' or not config.get('app_dir'):return None
    application=setup.safe_path(config['app_dir']);base=application.parent
    stable=destination(base,'maintenance')
    stable.mkdir(parents=True,exist_ok=True)
    previous=stable/'startup-settings.json'
    if previous.exists():
        saved=json.loads(previous.read_text(encoding='utf-8'))
        if saved.get('schema')!=1 or saved.get('kind')!='SetupSurvie managed Windows startup' or setup.safe_path(saved['work_dir'])!=app.work.resolve():
            raise setup.SetupError('Un autre démarrage utilise déjà ce dossier de maintenance.')
    executable=Path(python or sys.executable).resolve()
    paths=[str(executable.parent)]
    if (executable.parent/'Scripts').is_dir():paths.append(str(executable.parent/'Scripts'))
    # The installation's own tools first: after a move, PATH may still name the old
    # disk, where only the files locked during the copy remain.
    data=setup.safe_path(config['data_dir'])
    for relative,command in (('tools/Ollama','ollama.exe'),('tools/DockerDesktop/resources/bin','docker.exe')):
        folder=data/relative
        if (folder/command).is_file():paths.append(str(folder.resolve()))
    for command in ('docker','ollama'):
        value=find(command)
        if value:paths.append(str(Path(value).resolve().parent))
    # Persist a complete Docker Desktop location, including portable D: installs.
    desktop=None
    for docker in (data/'tools/DockerDesktop/resources/bin/docker.exe',find('docker')):
        if not docker:continue
        candidate=Path(docker).resolve().parent.parent.parent/'Docker Desktop.exe'
        if docker_desktop_complete(candidate):desktop=str(candidate);break
    own_ollama=data/'tools/Ollama/ollama.exe'
    state={'schema':1,'kind':'SetupSurvie managed Windows startup','work_dir':str(app.work.resolve()),
           'python':str(executable),'ollama':str(own_ollama) if own_ollama.is_file() else find('ollama'),'paths':list(dict.fromkeys(paths)),'desktop':desktop,
           'task_name':'SetupSurvie-Demarrage-'+hashlib.sha256(str(app.work.resolve()).casefold().encode()).hexdigest()[:8],
           'inference_default_migrated':True}
    setup.write_json(previous,state,private=True)
    for name in ('windows_background.py','startup-windows.ps1','stop-windows.ps1','windows-common.ps1','register-startup-windows.ps1','content-monitor.ps1','windows_resume.py','register-windows-resume.ps1','start-without-inference.ps1'):
        origin=setup.ROOT/'scripts'/name;target=destination(stable,name)
        if origin.resolve()==target.resolve():continue
        temporary=target.with_name(target.name+'.pending')
        shutil.copyfile(origin,temporary);durable.sync_file(temporary);durable.publish(temporary,target)
    return stable/'startup-windows.ps1'


def refresh(app,config):
    """Migrate only an already configured startup, preserving a disabled task."""
    if config.get('target')!='windows' or not config.get('app_dir'):return
    stable=setup.safe_path(config['app_dir']).parent/'maintenance'
    if not (stable/'startup-settings.json').is_file():return
    # Older managed launchers set this preference automatically. Migrate it
    # once; explicit pause markers (including gaming and failed starts) remain.
    saved=json.loads((stable/'startup-settings.json').read_text(encoding='utf-8'))
    if saved.get('schema')!=1 or saved.get('kind')!='SetupSurvie managed Windows startup' or setup.safe_path(saved['work_dir'])!=app.work.resolve():
        raise setup.SetupError('Un autre démarrage utilise déjà ce dossier de maintenance.')
    if (app.work/'transfer-guard.json').exists():return
    if not saved.get('inference_default_migrated') and config.get('inference_autostart') is False:
        marker=app.work/'inference-paused.json'
        if marker.is_file():
            try: reason=json.loads(marker.read_text(encoding='utf-8')).get('reason')
            except (OSError,ValueError,AttributeError): reason=None
            if reason=='windows_no_inference_autostart':marker.unlink()
        config={**config,'inference_autostart':True}
        setup.write_json(app.settings_path,config,private=True)
    launcher=prepare(app,config,preserve_preferences=True)
    if os.name=='nt':
        shell=shutil.which('powershell.exe')
        if not shell:raise setup.SetupError('PowerShell requis pour actualiser le démarrage géré.')
        setup.run([shell,'-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',
                   str(launcher.with_name('register-startup-windows.ps1')),'-WorkDir',str(app.work),'-RefreshOnly'],capture=True)
