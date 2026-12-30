from walk import *
def run(s,seq):
    out=[k+">"+str(s.key(k,0.35)["wid"]) + ("!OFF" if s.state()["offscreen"] else "") for k in seq.split()]
    print(seq,"\n  ",out)
s=Session("setup")
try: run(s,"right down right down down down down")
finally: s.close()
s=Session("computer")
try:
    s.focus("nav-songs"); s.key("ok",2); run(s,"down down down")
    s.focus("nav-playlists"); s.key("ok",1); s.key("ok",1.2); s.key("ok",2.5); s.focus("bar-track"); s.key("ok",1.5)
    run(s,"right right right down down down down down")
finally: s.close()
