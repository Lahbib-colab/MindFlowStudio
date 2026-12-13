import asyncio, json, sys
from playwright.async_api import async_playwright
URL='file:///home/claude/mindflow/src/web/index.html#nonews'
INIT="""window.__MSGS=[];window.webkit={messageHandlers:{mf:{postMessage:function(m){window.__MSGS.push(m)}}}};"""
async def main():
    errs=[]
    async with async_playwright() as p:
        b=await p.chromium.launch(executable_path='/usr/bin/google-chrome',args=['--no-sandbox'])
        pg=await b.new_page(viewport={'width':1280,'height':800},device_scale_factor=1)
        pg.on('console',lambda m: errs.append(m.text) if m.type in('error','warning') else None)
        pg.on('pageerror',lambda e: errs.append('PAGEERR '+str(e)))
        await pg.add_init_script(INIT)
        await pg.goto(URL); await pg.wait_for_timeout(700)
        await pg.screenshot(path='/tmp/shots/1_light.png')
        n=await pg.evaluate("document.querySelectorAll('.node').length"); print('nodes',n)
        # overlap check
        ov=await pg.evaluate("""()=>{const r=[...document.querySelectorAll('.nb')].map(e=>e.getBoundingClientRect());let c=0;for(let i=0;i<r.length;i++)for(let j=i+1;j<r.length;j++){const a=r[i],b=r[j];if(a.left<b.right&&b.left<a.right&&a.top<b.bottom&&b.top<a.bottom)c++}return c}""")
        print('overlaps',ov)
        # select + add child via keyboard
        await pg.click('.node.lv1 .nb >> nth=0'); await pg.keyboard.press('Tab'); await pg.wait_for_timeout(100)
        await pg.keyboard.type('Test enfant ajouté'); await pg.keyboard.press('Enter'); await pg.wait_for_timeout(600)
        print('nodes after add',await pg.evaluate("document.querySelectorAll('.node').length"))
        await pg.screenshot(path='/tmp/shots/2_added.png')
        # undo / redo
        await pg.evaluate("MF.undo()"); await pg.wait_for_timeout(100); print('after undo',await pg.evaluate("document.querySelectorAll('.node').length"))
        await pg.evaluate("MF.redo()"); await pg.wait_for_timeout(100)
        # layouts
        for l in ['tree','org','star']:
            await pg.click(f'#layoutSeg [data-layout={l}]'); await pg.wait_for_timeout(900)
            ov=await pg.evaluate("""()=>{const r=[...document.querySelectorAll('.nb')].map(e=>e.getBoundingClientRect());let c=0;for(let i=0;i<r.length;i++)for(let j=i+1;j<r.length;j++){const a=r[i],b=r[j];if(a.left<b.right&&b.left<a.right&&a.top<b.bottom&&b.top<a.bottom)c++}return c}""")
            print('layout',l,'overlaps',ov); await pg.screenshot(path=f'/tmp/shots/3_{l}.png')
        # dark theme
        await pg.evaluate("MF.cmd('theme','midnight')"); await pg.wait_for_timeout(300)
        await pg.click('.node.lv1 .nb >> nth=1'); await pg.wait_for_timeout(200)
        await pg.screenshot(path='/tmp/shots/4_dark.png')
        await pg.click('#itabs [data-tab=link]'); await pg.screenshot(path='/tmp/shots/5_dark_link.png')
        await pg.evaluate("MF.cmd('theme','sage')"); await pg.wait_for_timeout(200); await pg.screenshot(path='/tmp/shots/6_sage.png')
        # search
        await pg.evaluate("MF.cmd('find')"); await pg.keyboard.type('test'); await pg.wait_for_timeout(300); print('qc',await pg.inner_text('#qc'))
        await pg.evaluate("MF.cmd('theme','paper')")
        # export
        await pg.evaluate("MF.cmd('exportPNG')"); await pg.evaluate("MF.cmd('exportMD')"); await pg.evaluate("MF.cmd('exportFile')")
        msgs=await pg.evaluate("window.__MSGS.map(m=>({type:m.type,kind:m.kind,name:m.name,len:(m.base64||m.text||m.json||'').length,bg:m.bg,dark:m.dark,title:m.title}))")
        for m in msgs[-8:]: print(m)
        png=await pg.evaluate("window.__MSGS.filter(m=>m.kind==='png').pop().base64")
        import base64; open('/tmp/shots/export.png','wb').write(base64.b64decode(png))
        # import v1
        v1={"id":"map_x","title":"Ancienne carte","theme":"neon","rootId":"r","nodes":{"r":{"id":"r","parentId":None,"text":"Racine","x":0,"y":0,"style":{"bgColor":"#6366f1","fontFamily":"Georgia","fontSize":18,"shape":"diamond","lineColor":"#6366f1"}},"a":{"id":"a","parentId":"r","text":"Enfant A","x":250,"y":-80,"style":{"bgColor":"#1e293b","lineColor":"#ec4899","hasCheckbox":True,"checked":True}},"b":{"id":"b","parentId":"a","text":"Petit-enfant","x":500,"y":-80,"style":{}}}}
        await pg.evaluate("t=>MF.importText(t,'ancienne.json')",json.dumps(v1)); await pg.wait_for_timeout(500)
        print('v1 nodes',await pg.evaluate("document.querySelectorAll('.node').length")); await pg.screenshot(path='/tmp/shots/7_v1.png')
        # snapshot roundtrip
        snap=await pg.evaluate("MF.snapshot()"); print('snapshot bytes',len(snap))
        await pg.set_viewport_size({'width':900,'height':600}); await pg.wait_for_timeout(200); await pg.screenshot(path='/tmp/shots/8_small.png')
        await b.close()
    print('ERRORS:',errs)
asyncio.run(main())
