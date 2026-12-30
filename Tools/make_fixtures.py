import base64, io, zipfile, tarfile, gzip, struct, pathlib
root=pathlib.Path.home()/"workspace/zstory-voice"

A0="abcdefghijklmnopqrstuvwxyz"; A2="\0\n0123456789.,!?_#'\"/\\-:()"
def zchars(text):
    out=[]
    for ch in text:
        if ch==' ': out.append(0)
        elif ch in A0: out.append(A0.index(ch)+6)
        elif ch.isupper() and ch.lower() in A0: out += [4, A0.index(ch.lower())+6]
        elif ch in A2 and A2.index(ch)>0: out += [5, A2.index(ch)+6]
        elif ch=='\n': out += [5,7]
        else:
            code=ord(ch); out += [5,6,code>>5,code&31]
    return out
def zstring(text):
    z=zchars(text)
    while len(z)%3: z.append(5)
    out=bytearray()
    for i in range(0,len(z),3):
        w=(z[i]<<10)|(z[i+1]<<5)|z[i+2]
        if i+3>=len(z): w|=0x8000
        out+=struct.pack('>H',w)
    return bytes(out)
def dictword(text):
    z=zchars(text.lower())[:9]
    while len(z)<9: z.append(5)
    out=bytearray()
    for i in range(0,9,3):
        w=(z[i]<<10)|(z[i+1]<<5)|z[i+2]
        if i==6: w|=0x8000
        out+=struct.pack('>H',w)
    return bytes(out)

# Layout
mem=bytearray(4096)
def put(addr,data): mem[addr:addr+len(data)]=data
def putw(addr,v): mem[addr:addr+2]=struct.pack('>H',v)
abbrev=64
dict_addr=256
words=["help","look","north","quit"]
seps=b',."'
d=bytearray([len(seps)])+seps+bytearray([7])+struct.pack('>H',len(words))
entry_addrs={}
for w in words:
    entry_addrs[w]=dict_addr+len(d)
    d+=dictword(w)+b'\x00'
put(dict_addr,bytes(d))
globals_addr=512
text_buf=800; parse_buf=900
put(text_buf,bytes([60,0])+bytes(60))
put(parse_buf,bytes([10,0])+bytes(40))
obj_table=1024
# defaults 126 zero; objects at 1150, 2 entries 14 bytes
room=obj_table+126; lamp=room+14
prop_room=1200; prop_lamp=1230
name_room=zstring("Sample Room"); name_lamp=zstring("brass lamp")
put(prop_room,bytes([len(name_room)//2])+name_room+b'\x00')
put(prop_lamp,bytes([len(name_lamp)//2])+name_lamp+b'\x00')
# room: attrs 0, parent0 sibling0 child2 props
put(room,bytes(6)+struct.pack('>HHH',0,0,2)+struct.pack('>H',prop_room))
put(lamp,bytes(6)+struct.pack('>HHH',1,0,0)+struct.pack('>H',prop_lamp))
static_base=1400
code_addr=1400
code=bytearray(); labels={}; fixups=[]
def emit(*bs):
    for b in bs: code.append(b&0xFF)
def emitw(v): code.extend(struct.pack('>H',v&0xFFFF))
def label(n): labels[n]=code_addr+len(code)
# print intro
emit(0xB2); code.extend(zstring("Welcome to the ZStory Voice sample room.\nA brass lamp glows here. Type LOOK, NORTH, HELP or QUIT.\n"))
label('loop')
emit(0xB2); code.extend(zstring("> "))
# read text,parse -> store global16
emit(0xE4,0x0F); emitw(text_buf); emitw(parse_buf); emit(16)
# loadw parse,1 -> global17
emit(0xCF,0x1F); emitw(parse_buf); emit(1); emit(17)
# je global17, quitEntry branch to quit_label (short branch placeholder)
emit(0xC1,0x8F,17); emitw(entry_addrs['quit'])
branch_pos=len(code); emit(0x80,0)  # branch if true, long offset placeholder
# print "You typed: "
emit(0xB2); code.extend(zstring("You typed: "))
# loadb text,1 -> global18 (length)
emit(0xD0,0x1F); emitw(text_buf); emit(1); emit(18)
# print_table text+2, global18, 1
emit(0xFE,0x27); emitw(text_buf+2); emit(18); emit(1)
emit(0xB2); code.extend(zstring(".\nThe lamp flickers approvingly. Try QUIT when you are done.\n"))
# jump loop
emit(0x8C); jump_pos=len(code); emitw(0)
label('quit')
off=labels['quit']-(code_addr+branch_pos+2)+2
code[branch_pos]=0x80 | ((off>>8)&0x3F); code[branch_pos+1]=off&0xFF
emit(0xB2); code.extend(zstring("Goodbye from the sample room.\n"))
emit(0xBA)
# jump offset: target = pc_after_instruction + offset -2
pc_after=code_addr+jump_pos+2
off=labels['loop']-pc_after+2
code[jump_pos:jump_pos+2]=struct.pack('>h',off)
put(code_addr,bytes(code))
file_len=code_addr+len(code)
mem=mem[:file_len]
mem[0]=5; mem[1]=0
putw(2,1); putw(4,static_base); putw(6,code_addr); putw(8,dict_addr); putw(10,obj_table); putw(12,globals_addr); putw(14,static_base)
mem[18:24]=b'261230'
putw(24,abbrev); putw(26,(file_len+3)//4)
checksum=sum(mem[64:])&0xFFFF; putw(28,checksum)
story=bytes(mem)
(root/"Shared/SampleStory.swift").write_text(
"import Foundation\npublic enum SampleStory {\n public static let name = \"Sample Room (built-in)\"\n public static let data = Data(base64Encoded: \""+base64.b64encode(story).decode()+"\")!\n}\n")
print("story",len(story),"code",len(code),"quit entry",entry_addrs['quit'])

# Zip fixture with deflate + nested zip + story
inner=io.BytesIO()
with zipfile.ZipFile(inner,'w',zipfile.ZIP_DEFLATED) as z:
    z.writestr('nested/readme.txt','Nested hello from ZStory Voice test. '*20)
outer=io.BytesIO()
with zipfile.ZipFile(outer,'w',zipfile.ZIP_DEFLATED) as z:
    z.writestr('sample.z5',story)
    z.writestr('docs/walkthrough.txt','Type LOOK. '*50)
    z.writestr('inner.zip',inner.getvalue())
    z.writestr('../evil.txt','nope')
zip_b64=base64.b64encode(outer.getvalue()).decode()
# tar.gz fixture
tarbuf=io.BytesIO()
with tarfile.open(fileobj=tarbuf,mode='w:gz') as t:
    for name,data in [('game/sample.z5',story),('game/notes.txt',b'Notes here.')]:
        info=tarfile.TarInfo(name); info.size=len(data); t.addfile(info,io.BytesIO(data))
tgz_b64=base64.b64encode(tarbuf.getvalue()).decode()

# Blorb fixture: Exec ZCOD story, Snd 3 AIFF (tiny), Snd 4 OGGV fake header, Pict 1 PNG header, IFmd
def chunk(tag,data):
    out=tag.encode()+struct.pack('>I',len(data))+data
    if len(data)%2: out+=b'\x00'
    return out
aiff=b'FORM'+struct.pack('>I',36)+b'AIFF'+b'COMM'+struct.pack('>I',18)+struct.pack('>hIh',1,4,16)+bytes.fromhex('400eac44000000000000')+b'SSND'+struct.pack('>I',12)+struct.pack('>II',0,0)+b'\x00\x00\x10\x00\x00\x00\xf0\x00'
# AIFF in blorb: nested FORM chunk whose length includes form type + subchunks
aiff_chunk=b'FORM'+struct.pack('>I',len(aiff)-8)+aiff[8:]
ogg=b'OggS'+bytes(40)
png=b'\x89PNG\r\n\x1a\n'+bytes(20)
ifmd=b'<ifindex><story><bibliographic><title>Sample Room</title><author>ZStory Voice</author></bibliographic></story></ifindex>'
resources=[('Exec',0,chunk('ZCOD',story)),('Snd ',3,aiff_chunk),('Snd ',4,chunk('OGGV',ogg)),('Pict',1,chunk('PNG ',png))]
# RIdx first
ridx_len=4+len(resources)*12
offset=12+8+ridx_len+(ridx_len%2)
entries=b''; body=b''
for usage,num,data in resources:
    entries+=usage.encode()+struct.pack('>II',num,offset); body+=data; offset+=len(data)
ridx=chunk('RIdx',struct.pack('>I',len(resources))+entries)
form_body=b'IFRS'+ridx+body+chunk('IFmd',ifmd)
blorb=b'FORM'+struct.pack('>I',len(form_body))+form_body
blorb_b64=base64.b64encode(blorb).decode()

# MOD fixture: 1 pattern, note C-2 sample1, then empty rows; sample sine-ish
mod=bytearray(1084)
mod[0:8]=b'TESTMOD\x00'
# sample1 header at 20: length words 128 (256 bytes), volume 64, repeat 0/1
struct.pack_into('>H',mod,20+22,128); mod[20+25]=64; struct.pack_into('>H',mod,20+28,1)
mod[950]=1; mod[952]=0; mod[1080:1084]=b'M.K.'
pattern=bytearray(64*4*4)
pattern[0:4]=bytes([0x11,0xAC,0x10,0x00]) # sample1 period 428 effect0
mod+=pattern
import math
mod+=bytes((int(math.sin(i/8)*100))&0xFF for i in range(256))
mod_b64=base64.b64encode(bytes(mod)).decode()

(root/"Tests/Fixtures.swift").write_text(f'''import Foundation
enum Fixtures {{
 static let zip = Data(base64Encoded: "{zip_b64}")!
 static let tarGz = Data(base64Encoded: "{tgz_b64}")!
 static let blorb = Data(base64Encoded: "{blorb_b64}")!
 static let mod = Data(base64Encoded: "{mod_b64}")!
}}
''')
print("fixtures zip",len(outer.getvalue()),"tgz",len(tarbuf.getvalue()),"blorb",len(blorb),"mod",len(mod))
