"""Optional reference check on the development Mac with Python 3.9 audioop."""
import audioop,struct,subprocess,sys
actual=list(map(int,subprocess.check_output([sys.argv[1]]).splitlines()))
def first(i,n):
    return struct.unpack_from('<h',audioop.adpcm2lin(bytes([n<<4]),2,(0,i))[0])[0]
errors=[(i,n) for i in range(89) for n in range(16) if actual[16*i+n]!=first(i,n)]
packet=bytes((i*61+27)&255 for i in range(75*128))
reference=struct.unpack('<19200h', audioop.adpcm2lin(packet,2,None)[0])
assert len(actual)==1424+len(reference)
different=sum(a!=b for a,b in zip(actual[1424:],reference))
print("step indices with errors:",sorted(set(i for i,n in errors)))
print("mismatched changes:",len(errors),"/ 1424")
print("mismatched samples over 75 packets:",different,"/ 19200")
sys.exit(int(bool(errors or different)))
