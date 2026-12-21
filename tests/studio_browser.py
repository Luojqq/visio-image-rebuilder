"""Optional end-to-end test. Requires Playwright Chromium and desktop Office."""
import sys
import tempfile
import threading
from pathlib import Path
from zipfile import ZipFile

from PIL import Image
from playwright.sync_api import sync_playwright

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts.studio_server import server


def verify(page, root):
    errors = []
    page.on('pageerror', lambda exc: errors.append(str(exc)))
    page.set_default_timeout(120000)
    page.select_option('#lang', 'off')
    page.evaluate("""() => {
        const canvas = document.createElement('canvas');
        canvas.width=360; canvas.height=180;
        const c = canvas.getContext('2d');
        c.fillStyle='white'; c.fillRect(0,0,360,180);
        c.strokeRect(20,50,100,70); c.strokeRect(240,50,100,70);
        c.fillStyle='black'; c.fillRect(120,84,120,2);
        const dt = new DataTransfer();
        const data = Uint8Array.from(atob(canvas.toDataURL().split(',')[1]), s=>s.charCodeAt(0));
        for (const name of ['A.png','B.png','bad.png']) {
            dt.items.add(new File([name==='bad.png'?'invalid':data],name,{type:'image/png'}));
        }
        document.dispatchEvent(new DragEvent('drop',{dataTransfer:dt}));
    }""")
    page.locator('.bad').wait_for()
    assert page.locator('#count').inner_text() == '3'
    page.locator('.item').last.get_by_text('重试').click()
    page.locator('.bad').wait_for()
    page.locator('.item').last.get_by_title('移出队列').click()
    node = page.locator('[data-id="box1"]')
    rect = node.bounding_box()
    old = page.input_value('#x')
    page.mouse.move(rect['x']+15, rect['y']+15)
    page.mouse.down()
    page.mouse.move(rect['x']+38, rect['y']+18, steps=4)
    page.mouse.up()
    assert page.input_value('#x') != old
    page.click('#undo')
    assert page.input_value('#x') == old
    page.fill('#text','校对 A')
    page.locator('#text').blur()
    assert node.text_content() == '校对 A'
    page.check('input[value=pptx]')
    page.check('input[value=svg]')
    page.check('input[value=pdf]')
    page.click('#exportAll')
    page.locator('#exportAll:enabled').wait_for()
    print(page.locator('#queue').inner_text(), page.locator('#status').inner_text(), flush=True)
    assert page.locator('#panes img').count() == 2
    assert page.locator('#score').inner_text()
    assert page.locator('#panes img').last.evaluate('el=>el.complete && el.naturalWidth>0')
    outputs = list(root.glob('*/*/diagram.vsdx'))
    assert len(outputs) == 2
    for vsdx in outputs:
        for suffix in ('.vsdx','.pptx'):
            with ZipFile(vsdx.with_suffix(suffix)) as z:
                assert z.testzip() is None
        assert vsdx.with_suffix('.pdf').read_bytes().startswith(b'%PDF')
        assert b'<svg' in vsdx.with_suffix('.svg').read_bytes()
        with Image.open(vsdx.with_suffix('.png')) as img:
            img.verify()
    assert any('校对 A' in p.with_suffix('.json').read_text(encoding='utf8') for p in outputs)
    with page.expect_download() as download:
        page.click('#bundle')
    with ZipFile(download.value.path()) as archive:
        assert '001-A.png/diagram.pptx' in archive.namelist()
        assert '002-B.png/diagram.vsdx' in archive.namelist()
    page.click('#correct')
    page.locator('#correct:enabled').wait_for()
    assert '已纠错' in page.inner_text('#status'), page.inner_text('#status')
    assert list(root.glob('*/*/result/report.json'))
    assert not errors, errors


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as temp, server(output=Path(temp)) as app, sync_playwright() as pw:
        threading.Thread(target=app.serve_forever, daemon=True).start()
        try:
            browser = pw.chromium.launch()
            page = browser.new_page(viewport={'width': 1440, 'height': 900})
            page.goto('http://' + app.address)
            verify(page, app.root)
            browser.close()
            print('PASS: browser drop, retry, drag, undo, batch Office exports and correction')
        finally:
            app.shutdown()
