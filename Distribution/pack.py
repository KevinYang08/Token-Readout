"""Fail closed on new files. Never archive a parent of the application."""
from build import *
import re,stat

PREFIX=f'{TITLE} {TAG}'
ZNAME=f'Token-Readout-{TAG}-trial-{BUILD}-arm64.zip'
DEST=ROOT/TAG
FILES={'Contents/'+p for p in ['Info.plist','MacOS/TokenReadoutTrial','Helpers/node','Resources/Node-LICENSE.txt','_CodeSignature/CodeResources']}
FILES.update('Contents/Resources/'+p for p in RESOURCES)
def audit(app,formal=False):
    paths=list(app.rglob('*'))
    check(not any(p.is_symlink() for p in paths),'symlink')
    files={str(p.relative_to(app)) for p in paths if p.is_file()}
    check(files==FILES,'unexpected or missing files: '+str(files^FILES))
    info=plistlib.loads((app/'Contents/Info.plist').read_bytes())
    check((info['CFBundleIdentifier'],info['CFBundleShortVersionString'],info['CFBundleVersion'])==(BUNDLE,VERSION,BUILD),'wrong build')
    check(digest(app/'Contents/Helpers/node')==RUNTIME,'invalid node')
    check(digest(app/'Contents/Resources/Node-LICENSE.txt')==LICENSE,'invalid notice')
    for name in RESOURCES:
        check((app/'Contents/Resources'/name).read_bytes()==resource(name).read_bytes(),
              'resource mismatch: '+name)
    for name in FILES-{'Contents/Helpers/node','Contents/Resources/Node-LICENSE.txt'}:
        data=(app/name).read_bytes()
        for marker in [b'/Users/',Path.home().name.encode(),b'-----BEGIN PRIVATE KEY',b'chatHistorySummary',b'liveChatBins',b'PRIVATE_MARKER',b'snapshot.json']:
            check(marker not in data,'sensitive marker: '+name)
        check(not re.search(rb'sk-[A-Za-z0-9_-]{24,}|AKIA[A-Z0-9]{16}',data),'key-like content: '+name)
    for p in ['MacOS/TokenReadoutTrial','Helpers/node']:
        check(os.access(app/'Contents'/p,os.X_OK),'missing execute bit')
    verify_signature(app)
    print('Allowlist, signature, resources and privacy scan passed:',len(files),'app files')

def package():
    audit(OUT)
    DEST.parent.mkdir(exist_ok=True,parents=True)
    check(not DEST.exists(),'destination already exists, preserve previous release')
    docs=[HERE/'安装说明.txt',PROJECT/'LICENSE',PROJECT/'NOTICE.md']
    with tempfile.TemporaryDirectory(prefix='ReadoutPack-') as temp:
        base=Path(temp)
        stage=base/'distribution'
        stage.mkdir()
        out=stage/ZNAME
        with zipfile.ZipFile(out,'x',zipfile.ZIP_DEFLATED,compresslevel=6) as z:
            for rel in sorted(FILES):
                z.write(OUT/rel,PREFIX+'/'+APP+'/'+rel)
            for doc in docs: z.write(doc,PREFIX+'/'+doc.name)
        with zipfile.ZipFile(out) as z:
            check(z.testzip() is None and len(z.namelist())==len(FILES)+len(docs),'ZIP test failed')
        restore=base/'安装验证'
        run('ditto','-x','-k',out,restore)
        copy=restore/PREFIX/APP
        audit(copy)
        for rel in FILES:
            check(digest(copy/rel)==digest(OUT/rel),'round-trip mismatch: '+rel)
        for doc in docs: check(digest(restore/PREFIX/doc.name)==digest(doc),'notice mismatch')
        run(copy/'Contents/Helpers/node',HERE/'verify.mjs',env={'PATH':'/usr/bin:/bin','HOME':str(base)})
        qa=stage/'验收'
        qa.mkdir()
        for name in ['verify.mjs','另一台Mac验收.md']:
            shutil.copyfile(HERE/name,qa/name)
        manifest=''.join(digest(p)+'  '+p.relative_to(stage).as_posix()+'\n' for p in sorted(stage.rglob('*')) if p.is_file())
        (stage/'SHA256SUMS.txt').write_text(manifest)
        shutil.copytree(stage,DEST)
        run('shasum','-a','256','-c','SHA256SUMS.txt',cwd=DEST)
        print(digest(out),out.stat().st_size)
if __name__=='__main__': package()
