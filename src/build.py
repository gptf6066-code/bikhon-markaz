import base64,os
src=open('src/app.html').read()
def d(p,m): return f"data:{m};base64,"+base64.b64encode(open(p,'rb').read()).decode()
s=src.replace('{{LOGO}}',d('/home/claude/bk/logo.webp','image/webp')).replace('{{MARK}}',d('/home/claude/bk/mark.webp','image/webp')).replace('{{BANNER}}',d('/home/claude/bk/banner.webp','image/webp'))
os.makedirs('dist',exist_ok=True);open('dist/index.html','w').write(s);print(len(s))
