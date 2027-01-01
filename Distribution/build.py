"""Build the four-platform Trial from an explicit source and resource allowlist."""
import hashlib, os, plistlib, shutil, subprocess, sys, tarfile, tempfile, zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent / 'build'
PROJECT = HERE.parent
APP_SOURCE = PROJECT/'App'
RELEASE = dict(line.split('=',1) for line in (APP_SOURCE/'version.env').read_text().splitlines())
NAME = 'node-v26.13.1-darwin-arm64'
NODE_HASH = 'aec2514ea1ceb2ba52455e9ec65986f6749a06dd759e5db2a72e6889668c9735'
RUNTIME = '266dec4dce3a6cdcf5cdc38722a00cf5ae6a12cc51068d2a227655bbb75751ec'
LICENSE = '8e603aa87c70d36e497004f0dec63111511cb61b7d65ace12e10ea791599286c'
VERSION = RELEASE['VERSION']
BUILD = RELEASE['BUILD']
TAG = 'V'+VERSION
TITLE = 'Token Readout Trial'
BUNDLE = 'app.tokenreadout.desktop'
APP = TITLE+'.app'
OUT = ROOT/APP
RESOURCES = ['usage.mjs','AppIcon.icns','DeepSeekHarness.svg','Core/index.mjs'] + [
    'Adapters/'+p+'/index.mjs' for p in ('DSH','MiniMax','Codex','Grok')]
SOURCES = ['Dashboard','ModelPalette','ModelVisibilityPreferences','PaletteSettings',
           'Quota','Token','TrendScale','UnitPreferences','NodeRunner','ExchangeSettings',
           'UsageBoard','UsageLedger','UsageMetrics','UsageTrend','UsageAnalysis','UsageCoverage',
           'ProjectControls','WeeklyBoard','WeeklyCharts','WeeklyReport','ModelRateCard']

def resource(name):
    if name == 'AppIcon.icns':
        return ROOT/name
    if name in ('usage.mjs','DeepSeekHarness.svg'):
        return APP_SOURCE/name
    return PROJECT/name

def run(*args,**kwargs):
    subprocess.run(args, check=True,**kwargs)

def verify_signature(target):
    # Numeric-leading relative paths can be interpreted as process IDs by codesign.
    command = ['/usr/bin/codesign', '--verify', '--strict', '--deep']
    result = subprocess.run([*command, Path(target).resolve()])
    if result.returncode:
        control = subprocess.run(command + ['/usr/bin/true'])
        if control.returncode:
            raise RuntimeError('macOS 对系统文件 /usr/bin/true 的签名验证也失败了。'
                               '当前环境无法确认签名，请在本机终端重新验证。保留原签名。')
        raise RuntimeError(f'签名验证未通过，已停止。请检查 {target}')

def check(cond,description):
    if not cond: raise ValueError(description)

def digest(path):
    h=hashlib.sha256()
    with path.open('rb') as f:
        for part in iter(lambda:f.read(1<<20),b''): h.update(part)
    return h.hexdigest()

def write(p,data,mode=0o644):
    p.parent.mkdir(parents=True,exist_ok=True)
    p.write_bytes(data)
    p.chmod(mode)

def build(runtime):
    check(VERSION.replace('.','').isdigit() and BUILD.isdigit(),'invalid version')
    if runtime is not None: check(digest(runtime)==NODE_HASH,'Node archive digest mismatch')
    check(not ROOT.is_symlink() and not OUT.is_symlink(),'unsafe output')
    ROOT.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='ReadoutBuild-') as work:
        stage=Path(work)
        icon=stage/'AppIcon.icns'
        run(sys.executable, '-B', APP_SOURCE/'build_icon.py', icon)
        os.replace(icon,resource('AppIcon.icns'))
        app=stage/APP
        c=app/'Contents'
        r=c/'Resources'
        for path in RESOURCES:
            write(r/path,resource(path).read_bytes())
        info=dict(CFBundleIdentifier=BUNDLE,CFBundleName=TITLE,CFBundleDisplayName=TITLE,
                  CFBundleExecutable='TokenReadoutTrial',CFBundleShortVersionString=VERSION,
                  CFBundleVersion=BUILD,CFBundleIconFile='AppIcon.icns',CFBundlePackageType='APPL',
                  LSMinimumSystemVersion='14.0',NSPrincipalClass='NSApplication')
        write(c/'Info.plist',plistlib.dumps(info))
        sources=[name+'.swift' for name in SOURCES]
        for file in sources:
            write(stage/file,(APP_SOURCE/file).read_bytes())
        helper=c/'Helpers/node'
        if runtime is None:
            # Read only these two verified files, never run the downloaded app.
            archive=PROJECT/f'Token-Readout-{TAG}-trial-{BUILD}-arm64.zip'
            prefix=f'{TITLE} {TAG}/{APP}/Contents/'
            with zipfile.ZipFile(archive) as z:
                write(helper,z.read(prefix+'Helpers/node'),0o755)
                write(r/'Node-LICENSE.txt',z.read(prefix+'Resources/Node-LICENSE.txt'))
            check(digest(helper)==RUNTIME and digest(r/'Node-LICENSE.txt')==LICENSE,'runtime mismatch')
        else:
            with tarfile.open(runtime,'r:gz') as tar:
                for source,target,mode,h in [('bin/node',helper,0o755,RUNTIME),('LICENSE',r/'Node-LICENSE.txt',0o644,LICENSE)]:
                    write(target,tar.extractfile(NAME+'/'+source).read(),mode)
                    check(digest(target)==h,'unexpected runtime contents')
        verify_signature(helper)
        exe=c/'MacOS/TokenReadoutTrial'
        exe.parent.mkdir()
        run('swiftc','-D','TRIAL','-Osize','-parse-as-library','-target','arm64-apple-macos14.0',
            '-module-cache-path',stage/'cache','-file-prefix-map',str(stage)+'=.',
            *sources,'-o',exe,cwd=stage)
        # Keep the vendor signature and entitlements on the helper.
        run('codesign','--force','--sign','-','--options','runtime',app)
        verify_signature(app)
        check(not OUT.is_symlink() and not OUT.parent.is_symlink(),'unsafe output')
        if OUT.exists():
            meta=plistlib.loads((OUT/'Contents/Info.plist').read_bytes())
            check(meta['CFBundleIdentifier']==BUNDLE,'unrelated app at output')
            OUT.rename(stage/'previous.app')
        try:
            shutil.move(str(app),str(OUT))
        except Exception:
            if (stage/'previous.app').exists() and not OUT.exists(): (stage/'previous.app').rename(OUT)
            raise
        print('Built',OUT)

if __name__=='__main__':
    build(Path(sys.argv[1]).resolve() if len(sys.argv)>1 else None)
