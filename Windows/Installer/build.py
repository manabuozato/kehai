"""Build self-contained, machine-wide test MSIs from build-local.sh outputs."""
from pathlib import Path
import hashlib, re, subprocess, sys, uuid, tempfile
from xml.etree.ElementTree import Element, SubElement as add, ElementTree
import pefile

ROOT = Path(sys.argv[1]).resolve()
VERSION = sys.argv[2]
if not re.fullmatch(r'\d+\.\d+\.\d+', VERSION):
    raise ValueError("Expected major.minor.build")
CAMERA = '{1DE04D6A-9812-47F1-A071-4FEA16C724F5}'
UPGRADE = '{92D2830C-2AAF-4D37-B106-2B3143A32F05}'
NAME = 'Kehai wo kese'

def guid(key):
    return '{'+str(uuid.uuid5(uuid.UUID(UPGRADE), key)).upper()+'}'

def call(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True)

def build(arch):
    source = ROOT / ('win-'+arch)
    files = sorted(p for p in source.rglob('*') if p.is_file()
                   and p.suffix.lower() not in {'.pdb','.lib'} and p.name!='Readme.md')
    models = [p for p in files if p.parent == source/'Models']
    if models != [source/'Models'/'pphumanseg.onnx'] or models[0].read_bytes() != (Path(__file__).resolve().parents[1]/'Models'/'pphumanseg.onnx').read_bytes():
        raise ValueError('Wrong model payload')
    for notice in ('Apache-2.0.txt','PP-HumanSeg.txt'):
        if source/'Notices'/notice not in files:
            raise ValueError('Missing model notice: '+notice)
    exe = source / 'kehai wo kese.exe'
    dll = source / 'KehaiSource.dll'
    for p in (exe,dll,source/'onnxruntime.dll'):
        if pefile.PE(str(p),fast_load=True).FILE_HEADER.Machine != {'arm64':0xaa64,'x64':0x8664}[arch]:
            raise ValueError(p)
    for binary in (exe,source/'kehai wo kese.dll',dll):
        with pefile.PE(str(binary), fast_load=True) as pe:
            pe.parse_data_directories(directories=[pefile.DIRECTORY_ENTRY['IMAGE_DIRECTORY_ENTRY_RESOURCE']])
            entries = [t.entries for group in getattr(pe,'FileInfo',[]) for item in group
                       for t in getattr(item,'StringTable',[])]
            expected = {b'ProductName': NAME.encode(), b'ProductVersion': VERSION.encode(),
                        b'CompanyName': b'Manabu Ozato'}
            if not entries or any(any(e.get(k)!=v for k,v in expected.items()) for e in entries):
                raise ValueError(f'Unexpected signing metadata: {binary.name}')
    if uuid.UUID(CAMERA).bytes_le not in dll.read_bytes():
        raise ValueError('Wrong camera class in DLL')
    wx = Element('Wix',xmlns='http://schemas.microsoft.com/wix/2006/wi')
    product = add(wx,'Product',Id=guid(arch+'/'+VERSION),Name=NAME,Manufacturer='Manabu Ozato',
                  Language='1033',Version=VERSION,UpgradeCode=UPGRADE)
    add(product,'Package',InstallerVersion='500',Compressed='yes',InstallScope='perMachine')
    # During a major upgrade equal-version files may be costed before the old
    # product is removed. Always lay down the entire private app directory.
    add(product,'Property',Id='REINSTALLMODE',Value='amus')
    add(product,'Media',Id='1',Cabinet='payload.cab',EmbedCab='yes')
    add(product,'MajorUpgrade',DowngradeErrorMessage='A newer version of Kehai wo kese is installed.')
    osbuild=add(product,'Property',Id='KEHAIBUILD')
    add(osbuild,'RegistrySearch',Id='CurrentBuildNumber',Root='HKLM',Win64='yes',
        Key=r'SOFTWARE\Microsoft\Windows NT\CurrentVersion',Name='CurrentBuildNumber',Type='raw')
    add(product,'Condition',Message='Windows 11 or later is required.').text='Installed OR (VersionNT64 AND KEHAIBUILD >= 22000)'
    cpu=add(product,'Property',Id='KEHAICPU')
    add(cpu,'RegistrySearch',Id='HostCPU',Root='HKLM',Win64='yes',
        Key=r'SYSTEM\CurrentControlSet\Control\Session Manager\Environment',Name='PROCESSOR_ARCHITECTURE',Type='raw')
    machine='AMD64' if arch=='x64' else 'ARM64'
    add(product,'Condition',Message='Use the matching Windows processor version.').text=f'Installed OR KEHAICPU ~= "{machine}"'
    base=add(product,'Directory',Id='TARGETDIR',Name='SourceDir')
    pf=add(base,'Directory',Id='ProgramFiles64Folder')
    app=add(pf,'Directory',Id='INSTALLDIR',Name=NAME)
    menu=add(base,'Directory',Id='ProgramMenuFolder')
    feature=add(product,'Feature',Id='Main',Title=NAME,Level='1')
    dirs={source:app}
    def directory(d):
        if d not in dirs:
            dirs[d]=add(directory(d.parent),'Directory',Id='D'+str(len(dirs)),Name=d.name)
        return dirs[d]
    for p in files:
        rel=p.relative_to(source).as_posix()
        ident=hashlib.sha256(rel.encode()).hexdigest()[:24]
        component=add(directory(p.parent),'Component',Id='C'+ident,Guid=guid(arch+'/'+rel),Win64='yes')
        add(feature,'ComponentRef',Id='C'+ident)
        f=add(component,'File',Id='F'+ident,Name=p.name,Source=p.relative_to(ROOT).as_posix(),KeyPath='yes')
        if p==exe:
            add(f,'Shortcut',Id='StartKehai',Directory='ProgramMenuFolder',Name=NAME,WorkingDirectory='INSTALLDIR',Advertise='yes')
        if p==dll:
            reg=add(component,'RegistryKey',Root='HKLM',Key='Software\\Classes\\CLSID\\'+CAMERA+'\\InprocServer32')
            add(reg,'RegistryValue',Type='string',Value='[#F'+ident+']')
            add(reg,'RegistryValue',Name='ThreadingModel',Type='string',Value='Both')
    stem='Kehai-'+VERSION+'-'+arch
    wxs=ROOT/(stem+'.wxs')
    msi=ROOT/(stem+'.msi')
    if msi.exists(): raise FileExistsError(msi)
    ElementTree(wx).write(wxs,encoding='utf-8',xml_declaration=True)
    # wixl 0.106 only knows x64. Both targets use the 64-bit MSI tables.
    # The payload is native. Set the Windows Installer platform before signing.
    call('wixl','-a','x64','-o',msi.name,wxs.name)
    if arch=='arm64':
        call('msibuild',msi.name,'-s',NAME,'Manabu Ozato','Arm64;1033','{'+str(uuid.uuid4()).upper()+'}')
    # Make removal of an older build part of the installer rollback transaction.
    call('msibuild',msi.name,'-q',"UPDATE `InstallExecuteSequence` SET `Sequence`=1501 WHERE `Action`='RemoveExistingProducts'")
    summary=call('msiinfo','suminfo',msi.name)
    if ('Template: '+('Arm64' if arch=='arm64' else 'x64')+';1033') not in summary or 'Version: 500' not in summary:
        raise ValueError(summary)
    def table(name):
        return [line.split('\t') for line in call('msiinfo','export',msi.name,name).splitlines()[3:]]
    reg=table('Registry')
    assert len(reg)==2 and all(r[1]=='2' and CAMERA in r[2] for r in reg)
    assert len(table('File'))==len(files) and all(int(r[3]) & 256 for r in table('Component'))
    assert len(table('Shortcut'))==1 and len(table('Upgrade'))==2
    assert any(r[0]=='AppSearch' and int(r[2])<100 for r in table('InstallExecuteSequence'))
    with tempfile.TemporaryDirectory() as tmp:
        call('msiextract','-C',tmp,msi.name)
        unpacked=Path(tmp)/NAME
        for p in files:
            payload=(unpacked/p.relative_to(source)).read_bytes()
            if p.name.lower() in {'kehaicharacter.png','kehai.icns'} or (
                    p.name == 'kehai wo kese.dll' and b'character.png' in payload):
                raise ValueError('Unexpected branding resource in Windows build')
            root=str(Path.home())+'/'
            if any(root.encode(enc) in payload for enc in ('utf-8','utf-16le')):
                raise ValueError(f'Local home path in {p.name}')
            if payload!=p.read_bytes():
                raise ValueError(p)
    print('Verified',len(files),'files, camera registration and installer tables')
    print(hashlib.sha256(msi.read_bytes()).hexdigest(),msi)
for arch in sys.argv[3:] or ['arm64','x64']:
    build(arch)
