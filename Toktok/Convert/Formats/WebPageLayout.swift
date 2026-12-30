import CoreGraphics

/// 화면에서 넘겨 보던 페이지를 종이에 펼치는 계산과 스크립트. 스크립트는 페이지의 것과 다른 자리(`WKContentWorld`)에서 돈다.
enum WebPageLayout {
    static let margin: CGFloat = 36
    /// CSS 1픽셀이 차지하는 포인트. 14픽셀 글자가 7포인트보다 작아지지 않게 하고, 그래도 넘치면 종이를 키운다.
    private static let usualZoom: CGFloat = 0.8
    private static let smallestZoom: CGFloat = 0.5
    /// PDF 한 쪽의 가장 긴 변 (뷰어들이 여는 한계)
    private static let longestSide: CGFloat = 14_400

    struct Sheet: Equatable {
        let paper: CGSize
        let zoom: CGFloat

        /// 뷰의 크기는 정수로 올림되어, 맞추지 않으면 빈 쪽이 하나 더 생긴다
        var content: CGSize { CGSize(width: (paper.width - 2 * margin).rounded(.down), height: (paper.height - 2 * margin).rounded(.down)) }
        /// 이 종이에 들어가는 페이지 너비 (CSS 픽셀)
        var pageWidth: CGFloat { content.width / zoom }
    }

    /// `width` (CSS 픽셀) 가 다 들어가는 종이: A4 → 눕힌 A4 → 같은 비율로 더 큰 종이
    static func sheet(fitting width: CGFloat = 0) -> Sheet {
        let a4 = DocumentPDFRenderer.PageStyle.a4.pageSize
        for paper in [a4, CGSize(width: a4.height, height: a4.width)] {
            let content = paper.width - 2 * margin
            if width * smallestZoom <= content { return Sheet(paper: paper, zoom: min(usualZoom, content / max(width, 1))) }
        }
        let side = min(width * smallestZoom + 2 * margin, longestSide)
        return Sheet(paper: CGSize(width: side, height: side * a4.width / a4.height), zoom: (side - 2 * margin) / width)
    }

    /// 화면에서만 가려지는 내용을 펼친다: 스크롤 상자, 긴 코드 줄, 화면에 들어와야 부르는 그림, 화면에 붙어 다니는 상자.
    /// 먼저 다 읽고 나서 바꾼다. 번갈아 하면 바꿀 때마다 문서 전체를 다시 배치해 큰 문서에서 몇 분이 걸린다.
    static let unfold = """
    const sheet = new CSSStyleSheet();
    sheet.replaceSync(`
        :where(html) { overflow-wrap: break-word }
        pre, pre * { white-space: pre-wrap !important; overflow-wrap: break-word !important }
        * { transition: none !important }
        [toktok-hidden] { display: none !important }`);
    document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
    \(finishAnimations)
    const root = document.documentElement, body = document.body, width = root.clientWidth, height = innerHeight;
    const changes = [], opened = new Set(), positions = new Map();
    const set = (e, styles) => { for (const name in styles) e.style.setProperty(name, styles[name], 'important') };
    const isCut = (e) => e.scrollHeight > e.clientHeight + 1 || e.scrollWidth > e.clientWidth + 1;
    // 자리는 종이 너비가 정해질 때마다 `extent` 가 정한다. held: 화면이 아니라 변형된 상자에 붙은 것, grown: 아래쪽에 떠 있던 스크롤 상자
    globalThis.fixed = [];
    globalThis.held = new Set();
    globalThis.grown = new Set();
    const low = new Map();
    const visit = (e, clips, isHeld) => {
        const style = getComputedStyle(e), box = e.getBoundingClientRect(), position = style.position;
        if (style.display === 'none') return;
        positions.set(e, position);
        const isFixed = position === 'fixed' && e !== body && e !== root, isEmpty = box.width <= 0 || box.height <= 0;
        if (isFixed) fixed.push(e);
        // 변형된 상자 안에서는 `fixed` 도 화면이 아니라 그 상자에 붙어, 화면 아래에 있어도 숨긴 것이 아니다
        if (isFixed && isHeld) held.add(e);
        if (isFixed && !isEmpty && (box.right <= 0 || box.left >= width || (!isHeld && (box.bottom <= 0 || box.top >= height)))) return;
        if (isFixed && !isHeld && !isEmpty && box.top > height / 2) low.set(e, height - box.bottom);
        // 크기 없는 상자는 안의 것이 넘쳐 보인다. 넘치는 것을 감추면 접어 둔 것이다.
        const isShut = isEmpty && style.overflowX !== 'visible';
        if (position === 'absolute' && (((box.width > 0 || isShut) && box.right <= 0) || box.left > 2 * width || ((box.height > 0 || isShut) && box.bottom <= 0))) return;
        if (position === 'sticky') changes.push(() => set(e, { position: 'relative', inset: 'auto' }));
        if (style.contentVisibility === 'auto') changes.push(() => set(e, { 'content-visibility': 'visible' }));
        if (e.tagName === 'TABLE') {
            if (style.display === 'block') changes.push(() => set(e, { display: 'table' }));
            // 모서리를 둥글리려고 넘치는 것을 감춘 상자가 넓은 표의 끝 칸을 자른다. 화면낭독기용 1픽셀 상자는 그대로 둔다.
            for (const [clip, room, end] of clips) if (room > 16 && box.width > room + 1 && box.bottom <= end + 1) {
                changes.push(() => set(clip, end === Infinity ? { overflow: 'visible' } : { overflow: 'visible clip', 'border-radius': 0, ...(getComputedStyle(clip).display === 'block' && { display: 'flow-root' }) }));
            }
        }
        const scrolls = /auto|scroll/.test(style.overflowX + style.overflowY) || (e === body && style.overflowY === 'hidden');
        if (scrolls && style.visibility !== 'hidden' && !/^(TD|TH|TR|THEAD|TBODY|TEXTAREA|SELECT|BR)$/.test(e.tagName) && isCut(e)) {
            for (let parent = e; parent && !opened.has(parent); parent = parent.parentElement) opened.add(parent);
        }
        // 아래로 감춘 것이 있는 상자는 끝까지 보이던 표만, 옆으로만 펼친다. 접어 둔 것이 드러나지 않게.
        const hidesBelow = e !== root && e !== body && style.overflowY !== 'visible' && e.scrollHeight > e.clientHeight + 1;
        const inner = /hidden|clip/.test(style.overflowX) ? [...clips, [e, box.width, hidesBelow ? box.bottom : Infinity]] : clips;
        const isMoved = [style.transform, style.translate, style.rotate, style.scale, style.filter, style.perspective].some(value => value && value !== 'none');
        for (const child of e.children) visit(child, inner, isHeld || isMoved || /transform|filter|perspective/.test(style.willChange));
    };
    visit(root, [], false);
    for (const change of changes) change();
    for (const e of opened) {
        set(e, { overflow: 'visible', height: 'auto', 'max-height': 'none' });
        if (low.has(e)) {
            grown.add(e);
            set(e, { top: 'auto', bottom: low.get(e) + 'px' });
        } else if (/fixed|absolute/.test(positions.get(e))) set(e, { position: 'static' });
    }
    // 이미 온 것과 부를 주소가 없는 것은 기다려도 소식이 없다
    globalThis.lateFrames = [...document.querySelectorAll('iframe[loading=lazy][src]')]
        .filter(e => e.src !== 'about:blank' && e.contentDocument?.URL === 'about:blank').map(e => new Promise(done => e.addEventListener('load', done)));
    for (const e of document.querySelectorAll('[loading=lazy]')) e.loading = 'eager';
    """

    /// 서서히 나타나는 글은 다 나타난 모습으로. 끝이 없거나 스크롤을 따라가는 움직임은 없앤다.
    private static let finishAnimations = "for (const a of document.getAnimations()) { try { if (a.timeline === document.timeline) a.finish(); else a.cancel() } catch { a.cancel() } }"

    /// 그림이 다 오고 풀릴 때까지 기다리고, `fits` 면 종이보다 큰 그림을 줄인다. 끝내 오지 않은 그림의 수를 돌려준다.
    /// 풀리지 않은 그림은 PDF 에 빈칸으로 남는다. 종이 크기를 바꾸면 다른 그림을 부를 수 있어 그때마다 다시 한다.
    /// `limit` 은 모두 합쳐 기다리는 초.
    static let settle = """
    globalThis.deadline ??= performance.now() + limit * 1000;
    const timeout = new Promise(done => setTimeout(done, Math.max(1000, deadline - performance.now())));
    \(finishAnimations)
    const addresses = new Set(), began = performance.now();
    const collect = (style) => {
        for (const value of [style.backgroundImage, style.borderImageSource, style.listStyleImage, style.maskImage]) {
            if (value && value !== 'none') for (const match of value.matchAll(/url\\("([^"]+)"\\)/g)) addresses.add(match[1]);
        }
    };
    for (const e of document.querySelectorAll('*')) {
        // 큰 `data:` 배경을 수천 개가 나눠 쓰면 그 주소를 글로 받는 데만 십여 초가 걸린다
        if (performance.now() - began > 2000) break;
        collect(getComputedStyle(e));
        for (const part of ['::before', '::after']) {
            const style = getComputedStyle(e, part);
            if (style.content !== 'none') collect(style);
        }
    }
    globalThis.backgrounds ??= new Map();
    for (const address of addresses) if (!backgrounds.has(address)) {
        const image = new Image();
        image.src = address;
        backgrounds.set(address, image);
    }
    const images = [...document.images, ...backgrounds.values()], isReady = (i) => i.complete && i.naturalWidth > 0;
    for (const i of images) i.decoding = 'sync';
    const loaded = images.filter(i => !i.complete).map(i => new Promise(done => { i.addEventListener('load', done); i.addEventListener('error', done) }));
    const frames = Promise.race([Promise.all(globalThis.lateFrames ?? []), new Promise(done => setTimeout(done, 3000))]);
    await Promise.race([timeout, Promise.all([...loaded, frames])]);
    globalThis.lateFrames = [];
    await Promise.race([timeout, Promise.all(images.filter(isReady).map(i => i.decode().catch(() => {})))]);
    const widest = fits ? (document.body ?? document.documentElement).clientWidth : Infinity;
    const wide = [...document.querySelectorAll('img, video, canvas, iframe, svg:not(svg svg)')].map(e => [e, e.getBoundingClientRect()]).filter(([e, box]) => box.width > widest);
    for (const [e, box] of wide) {
        // viewBox 가 없는 그림은 줄지 않고 잘린다
        if (e.tagName === 'svg' && !e.hasAttribute('viewBox')) e.setAttribute('viewBox', `0 0 ${box.width} ${box.height}`);
        e.style.setProperty('width', widest + 'px', 'important');
        e.style.setProperty('max-width', 'none', 'important');
        if (e.tagName !== 'IFRAME') e.style.setProperty('height', 'auto', 'important');
    }
    return [...document.images].filter(i => !isReady(i)).length;
    """

    /// 보이는 내용의 [왼쪽 끝, 오른쪽 끝, 아래 끝]. 화면 밖 멀리 숨겨 둔 것(건너뛰기 링크)은 세지 않는다.
    static let extent = """
    const root = document.documentElement, body = document.body, width = root.clientWidth, range = document.createRange();
    const isSeen = (e) => e.checkVisibility({ opacityProperty: true, visibilityProperty: true });
    const original = globalThis.originalStyles ??= new Map();
    for (const [e, text] of original) { e.style.cssText = text; e.popover = null }
    original.clear();
    let bottom = Math.max(root.scrollHeight, body?.scrollHeight ?? 0);
    \(placeBars)
    const growsLeft = [root, body].some(e => { const s = e && getComputedStyle(e); return s && (s.direction === 'rtl' || /-rl$/.test(s.writingMode)) });
    let left = 0, right = width;
    const include = (box) => {
        if (box.width <= 0 || box.height <= 0) return;
        // 왼쪽으로 조금 밀어 둔 장식은 두고, 가운데 맞춘 넓은 표는 센다 (`usual` 은 A4 에 들어가는 너비)
        if (growsLeft || box.width > usual) left = Math.min(left, box.left);
        right = Math.max(right, box.right);
    };
    const visit = (e) => {
        const style = getComputedStyle(e), box = e.getBoundingClientRect();
        if (style.display === 'none') return;
        if (/absolute|fixed/.test(style.position) && (box.right < -width || box.left > 2 * width)) return;
        include(box);
        if (/hidden|clip/.test(style.overflowX) || (e.tagName === 'TABLE' && e.rows.length > 1000)) return;
        // 줄을 바꾸지 않는 글은 상자 밖으로 넘친다
        const overflows = /^(nowrap|pre)$/.test(style.whiteSpace);
        for (const child of e.childNodes) {
            if (child.nodeType === Node.ELEMENT_NODE) visit(child);
            else if (overflows && child.nodeType === Node.TEXT_NODE) { range.selectNodeContents(child); include(range.getBoundingClientRect()); }
        }
    };
    if (body && !/hidden|clip/.test(getComputedStyle(root).overflowX)) visit(body);
    return [left, right, bottom];
    """

    /// `extent` 의 앞부분: 화면에 붙은 상자의 자리를 정한다. 화면 밖에 숨겨 둔 메뉴는 빼고, 화면 아래에 붙은 띠는 본문을 가리지 않게 문서 끝으로 내린다.
    /// 부모를 바꾸지 않고 밀기만 한다. 옮겨 붙이면 부모를 따라 정해진 모양과 상자에 딸린 것이 흩어진다.
    private static let placeBars = """
    const set = (e, styles) => {
        if (!original.has(e)) original.set(e, e.style.cssText);
        for (const name in styles) e.style.setProperty(name, styles[name], 'important');
    };
    const stuck = (globalThis.fixed ?? []).filter(e => { e.removeAttribute('toktok-hidden'); return getComputedStyle(e).position === 'fixed' });
    const bars = [];
    for (const [e, box] of stuck.map(e => [e, e.getBoundingClientRect()])) {
        const isHeld = held.has(e);
        if (box.width <= 0 || box.height <= 0) continue;
        if (box.right <= 0 || box.left >= width || (!isHeld && (box.bottom <= 0 || box.top >= innerHeight))) { e.setAttribute('toktok-hidden', ''); continue; }
        const isLow = grown.has(e) || (box.top > innerHeight / 2 && box.height < innerHeight) || bars.some(([bar]) => bar.contains(e));
        if (isLow && !isHeld && isSeen(e)) bars.push([e, box]);
    }
    // 글이 한 화면보다 짧으면 띠를 화면에서 보던 자리에 두고, 글과 겹치면 그 위로 비킨다
    const isShort = bottom <= innerHeight + 1, contents = [], shifts = new Map();
    const cross = (a, b) => ({ left: Math.max(a.left, b.left), top: Math.max(a.top, b.top), right: Math.min(a.right, b.right), bottom: Math.min(a.bottom, b.bottom) });
    // 글과 그림, 색이나 테두리가 있는 상자의 보이는 부분. 접거나 잘라 둔 것은 빼고, 큰 상자는 바탕으로 보아 아래 끝만 센다. free: `absolute` 가 보이는 범위
    const gather = (e, clip, free) => {
        const style = getComputedStyle(e), box = e.getBoundingClientRect(), found = [];
        if (style.display === 'none' || bars.some(([bar]) => bar === e)) return;
        const mine = /absolute|fixed/.test(style.position) ? free : clip, inner = style.overflowY === 'visible' || e === body ? mine : cross(mine, box);
        const isPainted = style.backgroundColor !== 'rgba(0, 0, 0, 0)' || style.backgroundImage !== 'none' || style.borderWidth !== '0px';
        const isPicture = /^(img|svg|video|canvas|iframe|input|select|textarea|button)$/i.test(e.tagName);
        if (isPainted || isPicture) found.push([box, mine, isPicture || box.height < innerHeight / 2]);
        for (const child of e.childNodes) {
            if (child.nodeType === Node.ELEMENT_NODE) gather(child, inner, style.position === 'static' ? free : inner);
            else if (child.nodeType === Node.TEXT_NODE && child.data.trim()) { range.selectNode(child); found.push(...[...range.getClientRects()].map(line => [line, inner, true])); }
        }
        if (!isSeen(e)) return;
        for (const [box, clip, isWhole] of found) {
            const { left, top, right, bottom } = cross(box, clip);
            if (right > left + 1 && bottom > top) contents.push({ top: isWhole ? top : bottom, bottom });
        }
    };
    const page = { left: 0, top: 0, right: width, bottom };
    if (isShort && bars.length > 0) gather(body, page, page);
    const place = (top, size) => {
        let y = top;
        for (const box of contents.toSorted((a, b) => b.top - a.top)) if (box.top < y + size && box.bottom > y) y = box.top - size;
        if (!isShort || y < Math.min(top, innerHeight / 2)) {
            y = isShort ? Math.max(0, ...contents.map(box => box.bottom)) : bottom;
            bottom = Math.max(bottom, Math.ceil(y + size));
        }
        contents.push({ top: y, bottom: y + size });
        return y;
    };
    for (const [e, box] of bars) {
        // 띠 안에 또 붙어 있는 상자는 띠와 한 덩어리로 옮긴다
        const home = bars.find(([bar]) => bar.contains(e))[0];
        if (home === e) {
            const group = bars.filter(([bar]) => e.contains(bar)).map(([, box]) => box), top = Math.min(...group.map(box => box.top));
            shifts.set(e, place(top, Math.max(...group.map(box => box.bottom)) - top) - top);
        }
        // `fixed` 로 두면 WebKit 이 쪽마다 다른 자리에 그린다. 맨 위 층(popover)에서는 부모가 자르거나 밀지 않는다.
        // popover 의 기본 모양이 나오지 않게 제 모양을 적어 둔다. inert: 대화 상자가 초점을 받아 화면을 밀지 않게 한다.
        const style = getComputedStyle(e), look = ['display', 'overflow', 'padding', 'border-width', 'border-style', 'border-color', 'color', 'background-color'].map(name => [name, style.getPropertyValue(name)]);
        set(e, { ...Object.fromEntries(look), position: 'absolute', inset: '0 auto auto 0', margin: 0, 'box-sizing': 'border-box', width: box.width + 'px', height: box.height + 'px', 'break-inside': 'avoid' });
        if (home === e) { e.popover = 'manual'; e.inert = true; e.showPopover?.(); e.inert = false }
        const now = e.getBoundingClientRect();
        set(e, { translate: `${box.left - now.left}px ${box.top + shifts.get(home) - now.top}px` });
    }
    """

    /// 쪽마다 [위, 아래, 찍기 시작할 곳, 찍기를 멈출 곳]. 글줄·표의 행·그림의 가운데를 자르지 않고, 제목을 쪽 끝에 홀로 두지 않는다.
    ///
    /// WebKit 은 찍는 범위에 조금이라도 닿은 줄을 통째로 그린다. 그래서 앞뒤 쪽의 줄에는 닿지 않고 이 쪽의 줄에는 모두 닿게 찍는다.
    /// 둘 다 할 수 없으면(나란한 두 글의 줄 간격이 다를 때) 되풀이되더라도 빠지지 않는 쪽을 고른다.
    /// `pixel` 은 종이의 1포인트가 CSS 로 몇 픽셀인지: 찍는 범위는 정수 포인트로 넓혀진다.
    static let pages = """
    // boxes: 자르지 않을 것들 (`slack` 은 이웃과 겹쳐도 되는 만큼). lines: 찍을 범위를 정할 글줄 전부.
    const boxes = [], lines = [], breaks = [], thinnest = Math.max(4, 2 * pixel);
    const canFit = (top, bottom) => bottom > top && bottom - top < height;
    const keep = (top, bottom, { slack = 0, row = null, isLine = false } = {}) => canFit(top, bottom) && boxes.push({ top, bottom, slack, row, isLine }) > 0;
    const range = document.createRange();
    // isKept: 통째로 두는 상자 안. isSliced: 여러 단이나 반투명한 상자 안. 여기서는 WebKit 이 줄을 통째로 그리지 않고 찍는 범위에서 자른다.
    const visit = (node, lineHeight, isKept, isSliced) => {
        if (node.nodeType === Node.TEXT_NODE) {
            range.selectNodeContents(node);
            for (const { top, bottom, height: size } of range.getClientRects()) {
                if (!canFit(top, bottom)) continue;
                const leading = Math.max(0, lineHeight - size) / 2, overlap = lineHeight > 0 ? Math.max(0, size - lineHeight) : 0;
                if (!isKept) keep(top, bottom, { slack: isSliced ? Math.min(size / 4, overlap) : size / 4, isLine: true });
                // 이 줄이 앞 쪽에 있으면 적어도 `atLeast` 까지, 다음 쪽에 있으면 늦어도 `atMost` 부터 찍는다
                const [atLeast, atMost] = isSliced ? [bottom + 2 * pixel, top - 2 * pixel] : [top + 2 * pixel, bottom - 2 * pixel];
                lines.push({ top, bottom, judged: top + Math.min(size / 4, overlap / 2 + 2 * pixel), start: top - leading, end: bottom + leading, atLeast, atMost });
            }
            return;
        }
        if (node.nodeType !== Node.ELEMENT_NODE) return;
        const style = getComputedStyle(node), box = node.getBoundingClientRect(), isPicture = /^(img|svg|video|canvas|iframe)$/i.test(node.tagName);
        if (style.display === 'none') return;
        if (!isKept) {
            const isBreak = /^(page|left|right|recto|verso|always)$/;
            if (isBreak.test(style.breakBefore)) breaks.push(box.top);
            if (isBreak.test(style.breakAfter)) breaks.push(box.bottom);
            const isRow = node.tagName === 'TR', isWhole = isRow || isPicture || style.breakInside.startsWith('avoid');
            isKept = /^H[1-6]$/.test(node.tagName) ? keep(box.top, box.bottom + 48) : isWhole && keep(box.top, box.bottom, { row: isRow ? node : null });
        }
        if (isPicture && isKept) return;
        isSliced ||= style.columnCount !== 'auto' || style.columnWidth !== 'auto' || style.opacity !== '1' || style.filter !== 'none' || style.mixBlendMode !== 'normal' || style.maskImage !== 'none';
        // 여러 행에 걸친 칸은 행 사이에서 나뉜다
        for (const child of node.childNodes) visit(child, parseFloat(style.lineHeight) || 0, isKept && !(child.rowSpan > 1), isSliced);
    };
    if (document.body) visit(document.body, 0, false, false);
    boxes.sort((a, b) => a.top - b.top);
    lines.sort((a, b) => a.top - b.top);
    breaks.sort((a, b) => a - b);
    // 나란한 표의 선은 이웃한 두 행에 반씩 걸쳐 있다
    const ruleBelow = (row) => Math.max(0, ...[...row.cells].map(cell => getComputedStyle(cell)).map(style => style.borderCollapse === 'collapse' ? Math.ceil(parseFloat(style.borderBottomWidth) / 2) : 0));
    const result = [];
    let top = 0, from = 0, first = 0, firstLine = 0, next = 0;
    while (true) {
        const limit = top + height;
        let bottom = Math.min(limit, total);
        while (next < breaks.length && breaks[next] <= top + thinnest) next += 1;
        const isForced = next < breaks.length && breaks[next] < bottom;
        if (isForced) bottom = breaks[next];
        if (bottom >= total - thinnest) {
            result.push([top, bottom, from, bottom]);
            return result;
        }
        while (first < boxes.length && boxes[first].bottom <= top) first += 1;
        while (firstLine < lines.length && lines[firstLine].bottom <= top) firstLine += 1;
        let last = first, lastLine = firstLine;
        while (last < boxes.length && boxes[last].top < bottom + height / 4) last += 1;
        while (lastLine < lines.length && lines[lastLine].top < bottom + height / 4) lastLine += 1;
        const near = boxes.slice(first, last), nearLines = lines.slice(firstLine, lastLine);
        const gap = (boxes) => isForced ? bottom : boxes.reduceRight((cut, box) => box.top < cut && box.bottom > Math.min(cut + box.slack, limit) ? box.top : cut, bottom);
        const whole = gap(near.filter(box => !box.isLine));
        let cut = gap(near);
        // 여러 단의 줄은 조금 겹쳐도 되게 하고 한 번 더 찾는다
        if (cut <= top + thinnest || whole - cut > height / 4) cut = gap(near.map(box => box.isLine ? { ...box, slack: (box.bottom - box.top) / 4 } : box));
        if (cut <= top + thinnest || whole - cut > height / 4) {
            // 나란한 줄이 서로 엇갈려 자를 곳이 없거나 한참 위에만 있다: 쪽 끝에 걸친 줄 가운데 가장 위의 것 앞에서
            cut = Math.min(whole > top + height / 4 ? whole : bottom, ...nearLines.filter(line => line.top > top + thinnest && line.top < bottom && line.bottom > bottom).map(line => line.top));
            for (const line of nearLines.toReversed()) if (line.top < cut && line.top > Math.max(cut - 2 * pixel, top + thinnest)) cut = line.top;
        }
        const above = nearLines.filter(line => line.judged < cut && line.bottom <= limit), below = nearLines.filter(line => line.judged >= cut);
        const rules = near.filter(box => box.row && Math.abs(box.bottom - cut) < 1).map(box => ruleBelow(box.row));
        // 줄 간격이 좁아 이웃한 줄이 겹치면 그만큼은 두 쪽에 다 보인다. 이웃한 줄은 찍히지 않아 글자가 되풀이되지 않는다.
        bottom = Math.max(cut, ...rules.map(rule => cut + rule), ...above.map(line => line.bottom));
        const to = Math.max(Math.min(bottom, ...below.map(line => line.start - pixel)), ...above.map(line => line.atLeast));
        result.push([top, bottom, from, Math.max(Math.min(to, bottom), from + thinnest)]);
        top = cut;
        from = Math.max(top, Math.min(Math.max(top, ...above.map(line => line.end + pixel)), ...below.map(line => line.atMost)));
    }
    """
}
