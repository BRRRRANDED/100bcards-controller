param(
    [switch]$Visible,
    [switch]$AllowSleep,
    [string]$RunUntilUtc,
    [string]$StopFile,
    [string]$SaveSlot,
    [ValidateRange(0,99999)][int]$MaxPacks
)

$ErrorActionPreference = 'Stop'
$projectRoot = $PSScriptRoot
. (Join-Path $projectRoot 'ControllerTools.ps1')
$gameUrl = 'https://100bcards.com/'
$gameOrigin = 'https://100bcards.com'
$script:messageId = 0

$browserSource = @'

using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading.Tasks;

public sealed class GameBrowser : IDisposable
{
    [StructLayout(LayoutKind.Sequential)]
    private struct StartupInfo
    {
        public int Size;
        public IntPtr Reserved, Desktop, Title;
        public int X, Y, XSize, YSize, XChars, YChars, Fill, Flags;
        public short ShowWindow, ReservedSize;
        public IntPtr ReservedData, Input, Output, Error;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct StartupInfoEx
    {
        public StartupInfo Info;
        public IntPtr AttributeList;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ProcessInfo
    {
        public IntPtr Process, Thread;
        public int ProcessId, ThreadId;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool InitializeProcThreadAttributeList(
        IntPtr attributes, int count, int flags, ref IntPtr size);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool UpdateProcThreadAttribute(
        IntPtr attributes, uint flags, IntPtr attribute, IntPtr handles,
        IntPtr size, IntPtr previous, IntPtr returnSize);

    [DllImport("kernel32.dll")]
    private static extern void DeleteProcThreadAttributeList(IntPtr attributes);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CreateProcess(
        string application, StringBuilder command, IntPtr processSecurity,
        IntPtr threadSecurity, bool inherit, uint flags, IntPtr environment,
        string directory, ref StartupInfoEx info, out ProcessInfo process);

    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr handle);

    [DllImport("kernel32.dll")]
    public static extern uint SetThreadExecutionState(uint flags);

    private readonly AnonymousPipeServerStream commands;
    private readonly AnonymousPipeServerStream responses;
    private readonly BufferedStream reader;
    public Process Process { get; private set; }
    public bool Broken { get; set; }

    public GameBrowser(string executable, string profile, bool visible)
    {
        commands = new AnonymousPipeServerStream(PipeDirection.Out, HandleInheritability.Inheritable);
        try
        {
            responses = new AnonymousPipeServerStream(PipeDirection.In, HandleInheritability.Inheritable);
            reader = new BufferedStream(responses, 4096);
            string pipes = commands.GetClientHandleAsString() + "," + responses.GetClientHandleAsString();
            string arguments = "\"" + executable + "\""
                + " --user-data-dir=\"" + profile + "\""
                + " --remote-debugging-pipe --remote-debugging-io-pipes=" + pipes
                + " --no-first-run --no-default-browser-check --disable-background-timer-throttling"
                + " --disable-renderer-backgrounding --disable-backgrounding-occluded-windows"
                + (visible ? "" : " --headless --window-size=1080,900") + " about:blank";
            Process = Launch(executable, arguments, new[] {
                commands.ClientSafePipeHandle.DangerousGetHandle(),
                responses.ClientSafePipeHandle.DangerousGetHandle()
            });
            commands.DisposeLocalCopyOfClientHandle();
            responses.DisposeLocalCopyOfClientHandle();
        }
        catch
        {
            Dispose();
            throw;
        }
    }

    private static Process Launch(string executable, string arguments, IntPtr[] handles)
    {
        IntPtr size = IntPtr.Zero;
        InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref size);
        if (size == IntPtr.Zero)
            throw new Win32Exception(Marshal.GetLastWin32Error());
        IntPtr list = Marshal.AllocHGlobal(size);
        IntPtr buffer = IntPtr.Zero;
        bool initialized = false;
        try
        {
            initialized = InitializeProcThreadAttributeList(list, 1, 0, ref size);
            if (!initialized)
                throw new Win32Exception(Marshal.GetLastWin32Error());
            buffer = Marshal.AllocHGlobal(IntPtr.Size * handles.Length);
            Marshal.Copy(handles, 0, buffer, handles.Length);
            if (!UpdateProcThreadAttribute(list, 0, new IntPtr(0x00020002), buffer,
                new IntPtr(IntPtr.Size * handles.Length), IntPtr.Zero, IntPtr.Zero))
                throw new Win32Exception(Marshal.GetLastWin32Error());

            var info = new StartupInfoEx();
            info.Info.Size = Marshal.SizeOf(typeof(StartupInfoEx));
            info.AttributeList = list;
            ProcessInfo child;
            const uint extendedStartupInfoPresent = 0x00080000;
            if (!CreateProcess(executable, new StringBuilder(arguments), IntPtr.Zero, IntPtr.Zero,
                true, extendedStartupInfoPresent, IntPtr.Zero, null, ref info, out child))
                throw new Win32Exception(Marshal.GetLastWin32Error());

            try
            {
                return Process.GetProcessById(child.ProcessId);
            }
            finally
            {
                CloseHandle(child.Thread);
                CloseHandle(child.Process);
            }
        }
        finally
        {
            if (initialized)
                DeleteProcThreadAttributeList(list);
            Marshal.FreeHGlobal(buffer);
            Marshal.FreeHGlobal(list);
        }
    }

    public Task<string> Exchange(string message, int id)
    {
        return Task.Run(() =>
        {
            byte[] bytes = Encoding.UTF8.GetBytes(message + "\0");
            commands.Write(bytes, 0, bytes.Length);
            string prefix = "{\"id\":" + id.ToString(CultureInfo.InvariantCulture);
            while (true)
            {
                using (var frame = new MemoryStream())
                {
                    int next;
                    while ((next = reader.ReadByte()) > 0)
                    {
                        if (frame.Length >= 256 * 1024)
                            throw new IOException("Browser control response exceeded 256 KiB.");
                        frame.WriteByte((byte)next);
                    }
                    if (next < 0)
                        throw new EndOfStreamException("Chrome control pipe closed.");
                    string response = Encoding.UTF8.GetString(frame.ToArray());
                    // CDP emits compact JSON with the response id first.
                    if (response.StartsWith(prefix + ",", StringComparison.Ordinal))
                        return response;
                }
            }
        });
    }

    public void Dispose()
    {
        commands.Dispose();
        if (responses != null)
            responses.Dispose();
        if (Process != null)
            Process.Dispose();
    }
}

'@

$gameControls = @'
(expectedOrigin, claimPending, clickId, mode, fillName, packPriority) => {
    if (location.origin !== expectedOrigin) return {state: 'unavailable'};

    const byId = (id) => document.getElementById(id);
    const text = (element) => (element?.textContent || '').trim().replace(/\s+/g, ' ');
    const countFrom = (id) => {
        const value = text(byId(id)).match(/\d[\d,.]*/);
        return value ? Number(value[0].replace(/[,.]/g, '')) : null;
    };
    const packs = countFrom('homeCount');
    const stock = countFrom('pileCount');
    const level = countFrom('levelNum');
    const experienceBar = byId('levelBar');
    const experience = experienceBar?.querySelectorAll('i.on').length ?? null;
    const experienceLimit = experienceBar?.querySelectorAll('i').length || null;
    const trayPacks = [...(byId('tray')?.querySelectorAll('.tray-pack[data-pack]') || [])].reduce((total, slot) => {
        const value = text(slot.querySelector('.tray-count')).match(/\d[\d,.]*/);
        return total + (value ? Number(value[0].replace(/[,.]/g, '')) : 1);
    }, 0);
    const totalStock = stock === null ? null : stock + trayPacks;
    const chestBadge = byId('chestBadge');
    const chests = chestBadge ? (chestBadge.hidden ? 0 : countFrom('chestBadge')) : null;
    const loading = document.readyState === 'loading';
    const visible = (element) => {
        if (!element || element.closest('[hidden], [inert]')) return false;
        const rect = element.getBoundingClientRect();
        return rect.width > 0 && rect.height > 0 && getComputedStyle(element).visibility === 'visible';
    };
    const market = byId('marketView');
    const marketVisible = visible(market);
    const timerText = (id) => text(byId(id));
    const timer = (id) => {
        const value = timerText(id).match(/\d{1,2}:\d{2}(?::\d{2})?/);
        return value ? value[0].split(':').reduce((total, part) => total * 60 + Number(part), 0) : null;
    };
    const result = (state, extra = {}) => ({
        state, packs, stock, totalStock, chests, level, experience, experienceLimit, marketVisible, baseSeconds: timer('baseTimer'),
        shelfSeconds: timer('marketTimer'), goldSeconds: timer('freeTimer'),
        goldLabel: timerText('freeTimer'), ...extra
    });
    if (loading && (packs === null || !byId('pouch')?.getAttribute('aria-label'))) {
        return result('loading');
    }

    const action = (element, title, parent, id = element?.id, offer = '', beforeClick = null, scroll = !!offer) => {
        if (!(element instanceof HTMLButtonElement) || !visible(element) || element.disabled ||
            element.getAttribute('aria-disabled') === 'true' || element.getAttribute('aria-busy') === 'true' || !parent.contains(element)) return null;
        if (!title.test(element.getAttribute('aria-label') || text(element))) return null;

        const clicked = clickId === id;
        const bounds = element.getBoundingClientRect();
        let x = Math.round((Math.max(0, bounds.left) + Math.min(innerWidth, bounds.right)) / 2);
        let y = Math.round((Math.max(0, bounds.top) + Math.min(innerHeight, bounds.bottom)) / 2);
        if (!element.contains(document.elementFromPoint(x, y))) {
            if (!scroll) return null;
            if (clicked) {
                element.scrollIntoView({block: 'center', inline: 'nearest', behavior: 'instant'});
                const position = element.getBoundingClientRect();
                x = Math.round(position.left + position.width / 2);
                y = Math.round(position.top + position.height / 2);
                if (!element.contains(document.elementFromPoint(x, y))) return null;
            }
        }
        if (clicked) {
            if (beforeClick && !beforeClick()) return result('nameRequired');
            element.click();
        }
        return result('action', {id, x, y, clicked, offer, domOnly: !!offer});
    };
    const marketButton = () => action(byId('marketButton'), /^(?:\d+\s*)?(市场|市場|market)(?:\s*\d+)?$/i, document.body);
    const galleryOpen = () => visible(byId('binderView')) || byId('binderButton')?.classList.contains('selected');

    const dialogs = [...document.querySelectorAll('dialog[open], [role="dialog"], [aria-modal="true"]')].filter(visible);
    if (dialogs.length) {
        if (mode === 'paused') return result('paused');
        const dialog = dialogs[dialogs.length - 1];
        const pastInput = dialog.id === 'dialog' ? dialog.querySelector('input#pastInput') : null;
        const confirmPastName = pastInput ? dialog.querySelector('button[data-past]') : null;
        if (visible(pastInput) && visible(confirmPastName)) {
            const name = typeof fillName === 'string' ? fillName.trim() : '';
            const limit = Math.min(20, pastInput.maxLength > 0 ? pastInput.maxLength : 20);
            if (!name || name.length > limit || pastInput.readOnly || pastInput.disabled ||
                pastInput.value.trim()) return result('nameRequired');
            return action(confirmPastName, /^(确定|確定|confirm|ok)$/i, dialog, 'submitPastName', '', () => {
                pastInput.value = name;
                pastInput.dispatchEvent(new Event('input', {bubbles: true}));
                pastInput.dispatchEvent(new Event('change', {bubbles: true}));
                return pastInput.value.trim() === name;
            }) || result('nameRequired');
        }
        if (dialog.id === 'authorNote') {
            return action(byId('authorNoteClose'), /^(关闭|關閉|close)$/i, dialog) || result('dialog');
        }
        if (dialog.id === 'levelDialog') {
            return action(byId('levelDialogOk'), /^(太棒了[！!]?|great[!]?|awesome[!]?|ok[!]?)$/i, dialog) || result('dialog');
        }
        return result('dialog');
    }

    if (byId('levelChest')?.getAttribute('aria-busy') === 'true' ||
        document.body?.classList.contains('chest-collecting')) return result('chests');
    if (mode === 'gallery') {
        if (galleryOpen()) return result('gallery');
        return action(byId('binderButton'), /^(图鉴|圖鑑|collection)$/i, document.body) || result('transition');
    }
    if (mode === 'paused') return result('paused');
    if (mode === 'finish' && !visible(byId('resultView'))) {
        return visible(byId('homeView')) || marketVisible ? result('packLimit') : result('transition');
    }
    if (mode === 'market' && !marketVisible) return marketButton() || result('transition');

    if (marketVisible) {
        const freeLabel = /^(免费领取|免費領取|(?:claim )?free(?: claim)?)(?:\s*\d+)?$/i;
        const base = market.querySelector('button[data-base]');
        const gold = market.querySelector('button[data-free]');
        const shelves = [...market.querySelectorAll('button[data-claim]')];
        const marketAction = (button, label, id, name) => action(button, label, market, id, name);
        const claimed = [base && ['claimBase', base], gold && ['claimGold', gold],
            ...shelves.map((button) => ['claimShelf:' + button.dataset.claim, button])]
            .filter((item) => item && item[1].disabled && /^(?:已领取|已領取|claimed)/i.test(text(item[1])))
            .map((item) => item[0]);
        const candidates = [
            () => marketAction(gold, freeLabel, 'claimGold', '黄金名人包'),
            ...shelves.map((button) => () => {
                const shelf = button.closest('.offer');
                const name = text(shelf?.querySelector('.offer-name'));
                if (!/^\d+$/.test(button.dataset.claim || '') || !name ||
                    shelf.querySelector('.price, .cost, [data-price], [data-cost]')) return null;
                return marketAction(button, /^(领取|領取|claim)$/i, 'claimShelf:' + button.dataset.claim, name);
            }),
            () => marketAction(base, freeLabel, 'claimBase', '基础包 ×5')
        ];
        for (const choose of candidates) {
            const offer = choose();
            if (offer) return {...offer, claimed};
        }
        if (stock > 0 || chests > 0 || claimPending) {
            const home = action(byId('homeButton'), /^(主页|主頁|home)$/i, document.body);
            if (home) return {...home, claimed};
        }
        return result(base?.disabled ? 'cooldown' : 'transition', {claimed, remaining: timerText('baseTimer').match(/\d{1,2}:\d{2}(?::\d{2})?/)?.[0] ?? null});
    }

    const home = byId('homeView');
    const drawResult = byId('resultView');
    if (visible(drawResult)) {
        const back = text(byId('resultBackLabel')) || text(byId('resultBack'));
        const openedHere = /^(返回开包|返回開包|(?:back|return) to (?:opening|packs|open(?:ing)? packs))$/i.test(back);
        if (!openedHere) {
            return result(/^(返回图鉴|返回圖鑑|(?:back|return) to (?:the )?collection)$/i.test(back)
                ? 'gallery' : 'browse');
        }
        const stage = byId('cardStage');
        const face = byId('personCard');
        const badge = face?.querySelector('.rarity');
        const name = text(face?.querySelector('h2'));
        const rarity = text(badge).toUpperCase();
        const progress = text(byId('resultProgress')).match(/^(\d+)\s*\/\s*(\d+)$/)
            || drawResult.innerText.match(/(?:^|\n)\s*(\d+)\s*\/\s*(\d+)\s*(?:\n|$)/);
        const serial = text(face).match(/\bNO[.\s]+(\d+)/i)?.[1] ?? null;
        const cardIndex = progress ? Number(progress[1]) : null;
        const cardTotal = progress ? Number(progress[2]) : null;
        const cardToken = progress?.[1] ?? serial ?? '';
        let loot = null;
        if (visible(face) && visible(badge) && stage?.classList.contains('lit') &&
            name && serial && packs !== null && /^(N|R|SR|SSR|UR)$/.test(rarity)) {
            const style = getComputedStyle(badge);
            const colorTokens = (value) => value.match(/#(?:[a-f\d]{8}|[a-f\d]{6}|[a-f\d]{3})\b|rgba?\([^)]*\)/gi) || [];
            const declared = colorTokens(style.getPropertyValue('--chip'));
            const colors = declared.length ? declared : colorTokens(style.backgroundImage + ' ' + style.backgroundColor);
            loot = {key: [packs, cardIndex ?? 1, serial].join('|'), name, rarity, colors};
        }
        const report = (next) => ({...next, cardIndex, cardTotal, cardToken, loot});
        if (stage?.classList.contains('advancing')) return report(result('transition'));
        const nextCardLabel = /^(下一张|下一張|next card)(?:\s*[→›»])?$/i;
        const nextButtons = [...drawResult.querySelectorAll('button')].filter((button) =>
            visible(button) && nextCardLabel.test(button.getAttribute('aria-label') || text(button)));
        if (nextButtons.length === 1) {
            const next = action(nextButtons[0], nextCardLabel, drawResult, 'nextCard');
            if (next) return report(next);
        }
        const leave = /^(下一包|下一個卡包|返回开包|返回開包|next pack|back to (?:opening|packs|open(?:ing)? packs))(?:\s*[→›»])?$/i;
        const backButton = () => action(byId('resultBack'), /^(返回开包|返回開包|back to (?:opening|packs|open(?:ing)? packs))$/i, drawResult);
        const advance = mode === 'finish'
            ? backButton() || action(byId('againButton'), /^(返回开包|返回開包|back to (?:opening|packs|open(?:ing)? packs))$/i, drawResult)
            : action(byId('againButton'), leave, drawResult) || backButton();
        return report(advance || result('transition'));
    }
    if (galleryOpen()) return result('gallery');
    if (!visible(home)) return result(loading ? 'loading' : 'unknown');
    if (mode === 'scan') {
        const enterMarket = marketButton();
        if (enterMarket) return enterMarket;
    }
    if (chests > 0) {
        return action(byId('levelChest'), /^(宝箱|寶箱|chest|level chest)(?:\s*\d+)?$/i, home, 'openChest')
            || result('chests');
    }
    if (byId('stage')?.classList.contains('swapping')) return result('transition');
    const tray = byId('tray');
    const preferred = {
        gold: ['goldFamous:1', /^(?:黄金名人包|黃金名人包|gold(?:en)? (?:famous|celebrity)(?: pack)?)(?:\s+1\s*(?:张|張|cards?))?$/i],
        basic: ['base:1', /^(?:基础包|基礎包|basic pack|base pack)(?:\s+1\s*(?:张|張|cards?))?$/i]
    }[packPriority];
    if (tray && preferred) {
        const [key, label] = preferred;
        const choice = tray.querySelector('button.tray-pack[data-pack="' + key + '"]');
        const count = text(choice?.querySelector('.tray-count'));
        if (!/^×\s*0$/.test(count)) {
            const switchPack = action(choice, label, tray, 'selectPack:' + key, '', null, true);
            if (switchPack) return switchPack;
        }
    }
    if (stock === 0) return marketButton() || result('empty');
    return action(byId('pouch'), /^(点击开包，或向右拖动封口|點擊開包，或向右拖動封口|(?:click|tap) to open(?:[,. ]|$))/i, home)
        || result('transition');
}
'@

$giftControls = @'
(origin, step, code) => {
    if (location.origin !== origin) return {status:'unavailable'};
    const byId = id => document.getElementById(id);
    const visible = e => !!e && !e.closest('[hidden],[inert]') && e.getClientRects().length > 0;
    const text = e => (e?.textContent || '').trim().replace(/\s+/g, ' ');
    const matches = (e, pattern) => e instanceof HTMLButtonElement && visible(e) && !e.disabled &&
        e.getAttribute('aria-disabled') !== 'true' && pattern.test(e.getAttribute('aria-label') || text(e));
    const dialog = byId('dialog');
    const field = dialog?.querySelector('textarea#giftInput');
    const submit = dialog?.querySelector('button[data-gift="claim"]');
    const confirm = dialog?.querySelector('button[data-gift="confirm"]');
    const resultVisible = visible(byId('resultView'));
    const back = byId('resultBack');
    const giftResult = resultVisible && /^(返回|back)$/i.test(text(byId('resultBackLabel')));
    const giftLabel = /^(礼物|禮物|gifts?)$/i;
    const claimLabel = /^(领取|領取|确认领取|確認領取|claim|confirm claim)$/i;
    const amount = text(dialog?.querySelector('#giftQuota')).match(/(\d+)\s*\/\s*(\d+)/);
    const message = text(dialog?.querySelector('#giftMessage'));
    if (dialog?.open && giftLabel.test(text(byId('dialogTitle')))) {
        if ((amount && Number(amount[1]) >= Number(amount[2])) ||
            /礼物已领完|禮物已領完|daily gift limit/i.test(message)) return {status:'quota'};
        if (step !== 'open' && step !== 'submit') {
            if (/已拥有|已擁有|already (?:have|own)/i.test(message)) return {status:'owned'};
            if (/无法识别|無法識別|not recognized|invalid/i.test(message)) return {status:'invalid'};
        }
        if (step === 'open' && visible(field)) return {status:'ready'};
        if (step === 'submit' && visible(field) && !field.readOnly && !field.disabled && matches(submit, claimLabel)) {
            field.value = code;
            field.dispatchEvent(new Event('input', {bubbles:true}));
            if (field.value !== code) return {status:'blocked'};
            submit.click();
            return {status:'submitted'};
        }
        if (step === 'confirm' && matches(confirm, claimLabel) && !visible(field)) {
            confirm.click();
            return {status:'confirmed'};
        }
    }
    if (giftResult && (step === 'verify' || step === 'return')) {
        if (step === 'return' && matches(back, /^(返回|back)$/i)) {
            back.click();
            return {status:'returned'};
        }
        const rarity = text(byId('personCard')?.querySelector('.rarity')).toUpperCase();
        if (/^(N|R|SR|SSR|UR)$/.test(rarity)) return {status:'received',rarity};
    }
    if (step === 'open' && !document.querySelector('dialog[open]') && !resultVisible && visible(byId('homeView'))) {
        const entry = byId('giftButton');
        if (!matches(entry, giftLabel)) return {status:'locked'};
        entry.click();
        return {status:'opened'};
    }
    return {status:'blocked'};
}
'@

function Invoke-GameGiftStep($Browser, [string]$Session, [string]$Origin, [string]$Step, [string]$Code = '') {
    $originJson = ConvertTo-Json -Compress -InputObject $Origin
    $stepJson = ConvertTo-Json -Compress -InputObject $Step
    $codeJson = ConvertTo-Json -Compress -InputObject $Code
    $response = Invoke-BrowserCommand $Browser 'Runtime.evaluate' @{
        expression = "($giftControls)($originJson, $stepJson, $codeJson)"
        returnByValue = $true
    } $Session
    if ($response.exceptionDetails -or !$response.result.value) { throw '未能读取游戏礼物界面。' }
    return $response.result.value
}

function Invoke-GameGiftBatch($Browser, [string]$Session, [string]$Origin, [string]$PauseFile, [string[]]$Codes) {
    $received = $owned = $invalid = $ssr = $ur = 0
    $ended = '已处理清单'
    foreach ($code in $Codes) {
        if (!(Test-GameRunActive) -or ![IO.File]::Exists($PauseFile)) {
            $ended = '操作已中止'
            break
        }

        $page = Invoke-GameGiftStep $Browser $Session $Origin 'open'
        if ($page.status -eq 'opened') {
            $page = Invoke-GameGiftStep $Browser $Session $Origin 'open'
        }
        if ($page.status -eq 'ready') {
            $page = Invoke-GameGiftStep $Browser $Session $Origin 'submit' $code
        }
        if ($page.status -eq 'submitted') {
            Wait-GameDelay 250
            if (!(Test-GameRunActive) -or ![IO.File]::Exists($PauseFile)) {
                $ended = '操作已中止'
                break
            }
            $page = Invoke-GameGiftStep $Browser $Session $Origin 'confirm'
        }
        if ($page.status -eq 'confirmed') {
            for ($attempt = 0; $attempt -lt 5; $attempt++) {
                Wait-GameDelay 250
                if (!(Test-GameRunActive)) { break }
                $page = Invoke-GameGiftStep $Browser $Session $Origin 'verify'
                if ($page.status -ne 'blocked') { break }
            }
        }
        if ($page.status -eq 'received') {
            $received++
            if ($page.rarity -eq 'SSR') { $ssr++ }
            if ($page.rarity -eq 'UR') { $ur++ }
            $next = Invoke-GameGiftStep $Browser $Session $Origin 'return'
            if ($next.status -eq 'returned') { continue }
            $ended = '已领取，需手动返回主页'
            break
        }
        if ($page.status -eq 'owned') { $owned++; continue }
        if ($page.status -eq 'invalid') { $invalid++; continue }

        $ended = switch ($page.status) {
            'quota' { '已达到游戏今日礼物限额' }
            'locked' { '礼物入口尚未开放，请检查游戏等级' }
            default { '游戏页尚未就绪或存在其他弹窗，请回到主页后重试' }
        }
        break
    }

    Write-GameLog "礼物处理：$ended。领取 $received（SSR $ssr、UR $ur），已拥有 $owned，无法识别 $invalid。"
}

$collectionScanner = @'
(expectedOrigin) => {
    if (location.origin !== expectedOrigin) return null;
    const byId = (id) => document.getElementById(id);
    const readable = (e) => !!e && !e.closest('[hidden],[inert]') && e.getClientRects().length > 0;
    if (!readable(byId('marketView')) || document.querySelector('dialog[open]') || readable(byId('levelDialog'))) return null;

    const market = byId('marketButton');
    const collection = byId('binderButton');
    const all = byId('allTab');
    const favorites = byId('favoritesTab');
    const filter = byId('tierFilter');
    const list = byId('binderList');
    const pager = byId('binderPager');
    if (![market,collection,all,favorites,filter,list,pager].every(Boolean)) return null;
    const text = (e) => (e?.getAttribute('aria-label') || e?.textContent || '').trim();
    const click = (element, label) => {
        if (!(element instanceof HTMLButtonElement) || !readable(element) || element.disabled ||
            location.origin !== expectedOrigin || (label && !label.test(text(element)))) return false;
        element.click();
        return true;
    };
    const tabMarket = /^(?:\d+\s*)?(市场|市場|market)(?:\s*\d+)?$/i;
    const size = () => list.querySelectorAll('article.binder-card button.binder-open[data-person]').length;
    const page = () => {
        if (pager.hidden) return {at: 1, total: 1};
        const match = pager.querySelector('span')?.textContent.match(/^\s*(\d+)\s*\/\s*(\d+)\s*$/);
        if (!match) throw new Error('Collection pager unavailable');
        return {at: Number(match[1]), total: Number(match[2])};
    };
    const move = (direction) => click(pager.querySelector('button[data-page="' + direction + '"]'),
        direction > 0 ? /^(下一页|下一頁|next page)$/i : /^(上一页|上一頁|previous page)$/i);
    const selectedTier = () => filter.querySelector('button[data-tier][aria-pressed="true"]');
    const started = performance.now();
    const snapshot = (tier, rarity) => {
        const tab = filter.querySelector('button[data-tier="' + tier + '"]');
        if (!tab || !new RegExp('^' + rarity + '$','i').test(text(tab))) return null;
        if (tab.getAttribute('aria-pressed') !== 'true' && !click(tab)) return null;
        let state = page();
        if (state.total === 1) return size();
        if (state.at === state.total) {
            if (!move(-1)) return null;
            state = page();
        }
        const perPage = size();
        if (!perPage || state.at >= state.total) return null;
        while (state.at < state.total) {
            if (performance.now() - started > 2400 || !move(1)) return null;
            const next = page();
            if (next.at !== state.at+1 || next.total !== state.total) return null;
            state = next;
        }
        return (state.total-1)*perPage + size();
    };

    if (!click(collection,/^(图鉴|圖鑑|collection)$/i) || !readable(byId('binderView'))) return null;
    const previousTier = selectedTier();
    const previousFavorites = favorites.getAttribute('aria-pressed') === 'true';
    let previousPage = 1;
    let counts = null;
    try {
        previousPage = page().at;
        if (all.getAttribute('aria-pressed') !== 'true' && !click(all,/^(全部|all)$/i)) return null;
        const ssr = snapshot(3,'SSR');
        const ur = snapshot(4,'UR');
        if (ssr !== null && ur !== null) counts = {ssr, ur};
    } catch {
        counts = null;
    } finally {
        const currentTier = selectedTier();
        if (currentTier !== previousTier) click(previousTier || currentTier);
        if (previousFavorites) click(favorites,/^(已收藏|favorites|favourites)$/i);
        try {
            let state = page();
            while (state.at !== previousPage && previousPage <= state.total && performance.now()-started < 2800) {
                if (!move(state.at < previousPage ? 1 : -1)) break;
                const moved = page();
                if (moved.at === state.at) break;
                state = moved;
            }
        } catch {}
        click(market,tabMarket);
    }
    return counts;
}
'@

function Find-Chrome {
    $programFiles32 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    $candidates = @(
        Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'
        if ($programFiles32) { Join-Path $programFiles32 'Google\Chrome\Application\chrome.exe' }
        Join-Path $env:LOCALAPPDATA 'Google\Chrome\Application\chrome.exe'
    )
    $executable = $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    if (!$executable) { throw '未找到 Google Chrome。' }
    return $executable
}

function Initialize-BrowserControl {
    if ('GameBrowser' -as [type]) { return }
    [IO.Directory]::CreateDirectory($script:compileRoot) | Out-Null
    $savedTemp = $env:TEMP
    $savedTmp = $env:TMP
    try {
        $env:TEMP = $script:compileRoot
        $env:TMP = $script:compileRoot
        Add-Type -TypeDefinition $browserSource
    } finally {
        $env:TEMP = $savedTemp
        $env:TMP = $savedTmp
    }
}

function Invoke-BrowserCommand($Browser, [string]$Method, [hashtable]$Parameters = @{}, [string]$Session = '') {
    $script:messageId++
    $command = @{ id = $script:messageId; method = $Method; params = $Parameters }
    if ($Session) { $command.sessionId = $Session }
    $json = $command | ConvertTo-Json -Compress -Depth 12
    $reply = $Browser.Exchange($json, $script:messageId)
    try {
        if (!$reply.Wait(12000)) { throw "Chrome 响应超时 ($Method)。" }
    } catch {
        $Browser.Broken = $true
        throw
    }

    $response = $reply.Result | ConvertFrom-Json
    if ($response.error) { throw "Chrome 操作失败 ($Method)。$($response.error.message)" }
    return $response.result
}

function Connect-GameTab($Browser, [string]$Url) {
    $targets = (Invoke-BrowserCommand $Browser 'Target.getTargets').targetInfos
    $blank = $targets | Where-Object { $_.type -eq 'page' -and $_.url -eq 'about:blank' } | Select-Object -First 1
    $targetId = if ($blank) { $blank.targetId } else {
        (Invoke-BrowserCommand $Browser 'Target.createTarget' @{url = 'about:blank'}).targetId
    }
    $session = (Invoke-BrowserCommand $Browser 'Target.attachToTarget' @{targetId = $targetId; flatten = $true}).sessionId
    Invoke-BrowserCommand $Browser 'Page.navigate' @{url = $Url} $session | Out-Null
    return $session
}

function Get-GameState($Browser, [string]$Session, [string]$Origin, [bool]$ClaimPending = $false, [string]$ClickId = '', [string]$Mode = '', [string]$FillName = '', [string]$PackPriority = '') {
    $quotedOrigin = ConvertTo-Json -Compress -InputObject $Origin
    $pendingJson = ConvertTo-Json -Compress -InputObject $ClaimPending
    $clickJson = ConvertTo-Json -Compress -InputObject $ClickId
    $modeJson = ConvertTo-Json -Compress -InputObject $Mode
    $nameJson = ConvertTo-Json -Compress -InputObject $FillName
    $priorityJson = ConvertTo-Json -Compress -InputObject $PackPriority
    $response = Invoke-BrowserCommand $Browser 'Runtime.evaluate' @{
        expression = "($gameControls)($quotedOrigin, $pendingJson, $clickJson, $modeJson, $nameJson, $priorityJson)"
        returnByValue = $true
    } $Session
    if ($response.exceptionDetails -or !$response.result.value) { throw '未能读取游戏界面。' }
    return $response.result.value
}

function Read-GameCollection($Browser, [string]$Session, [string]$Origin) {
    $site = ConvertTo-Json -Compress -InputObject $Origin
    $response = Invoke-BrowserCommand $Browser 'Runtime.evaluate' @{
        expression = "($collectionScanner)($site)"
        returnByValue = $true
    } $Session
    $outcome = $response.result.value
    if (!$response.exceptionDetails -and $outcome -and $null -ne $outcome.ssr -and $null -ne $outcome.ur) {
        return [ordered]@{ssr=$outcome.ssr;ur=$outcome.ur;verifiedUtc=[DateTime]::UtcNow.ToString('o')}
    }
}

function Close-GameBrowser($Browser) {
    if (!$Browser) { return }
    try {
        if (!$Browser.Process.HasExited) {
            if (!$Browser.Broken) {
                try { Invoke-BrowserCommand $Browser 'Browser.close' | Out-Null } catch { }
            }
            if (!$Browser.Process.WaitForExit(4000)) { $Browser.Process.Kill() }
        }
    } finally {
        $Browser.Dispose()
    }
}

function Write-GameLog([string]$Message) {
    $line = '{0:yyyy-MM-dd HH:mm:ss} {1}' -f [DateTime]::Now, $Message
    Write-Host $line
    try {
        if ((Test-Path -LiteralPath $script:logFile) -and (Get-Item -LiteralPath $script:logFile).Length -ge 1048576) {
            Move-Item -LiteralPath $script:logFile -Destination "$script:logFile.1" -Force
        }
        Add-Content -LiteralPath $script:logFile -Value $line -Encoding UTF8
    } catch {
        Write-Host "无法写入日志。$($_.Exception.Message)"
    }
}

function Test-GameRunActive {
    return ([DateTime]::UtcNow -lt $script:runDeadline -and
        (!$StopFile -or ![IO.File]::Exists($StopFile)))
}

function Wait-GameDelay([int]$Milliseconds) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ((Test-GameRunActive) -and $timer.ElapsedMilliseconds -lt $Milliseconds) {
        $left = $Milliseconds - $timer.ElapsedMilliseconds
        if ($left -gt 0) { Start-Sleep -Milliseconds ([int][Math]::Min(1000, $left)) }
    }
}

function Save-CardDraw($Page) {
    $card = $Page.loot
    if (!$card -or $card.rarity -notin 'SSR','UR' -or $script:knownDraws.Contains([string]$card.key)) { return }
    $entry = [ordered]@{
        utc = [DateTime]::UtcNow.ToString('o')
        key = $card.key
        source = 'draw'
        name = $card.name
        rarity = $card.rarity
        colors = @($card.colors | Select-Object -First 12)
    }
    $line = ($entry | ConvertTo-Json -Compress -Depth 3) + [Environment]::NewLine
    try {
        [IO.File]::AppendAllText($script:drawLog,$line,[Text.UTF8Encoding]::new($false))
        [void]$script:knownDraws.Add([string]$card.key)
        $script:nextCollectionScan = [DateTime]::MinValue
        if ($entry.rarity -in 'SSR','UR') { Write-GameLog "$($entry.rarity)  $($entry.name)" }
    } catch [IO.IOException] {
        Write-GameLog '出货记录暂时无法写入。'
    }
}

function Update-WorkerOptions {
    $now = [DateTime]::UtcNow
    if ($now -lt $script:nextOptionRead) { return }
    $script:nextOptionRead = $now.AddSeconds(1)
    $stamp = [IO.File]::GetLastWriteTimeUtc($script:settingsFile)
    if ($stamp -eq $script:lastOptionStamp) { return }
    try {
        $opts = $null
        if ([IO.File]::Exists($script:settingsFile)) {
            if ((Get-Item -LiteralPath $script:settingsFile).Length -gt 4096) { return }
            $opts = Get-Content -LiteralPath $script:settingsFile -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        $script:workerSpeed = if ($opts.speed -eq 'standard') { 'standard' } else { 'fast' }
        $script:workerNameMode = if ($opts.nameMode -in 'fixed','off') { [string]$opts.nameMode } else { 'fictional' }
        $script:workerPackPriority = if ($opts.packPriority -in 'gold','basic') { [string]$opts.packPriority } else { '' }
        $chosen = ([string]$opts.fixedName).Trim()
        $script:workerFixedName = if ($chosen.Length -le 20 -and $chosen -notmatch '[\p{Cc}\p{Cf}]') { $chosen } else { '' }
        $script:lastOptionStamp = $stamp
    } catch [System.IO.IOException] { }
      catch [ArgumentException] { }
}

function Write-PanelState([string]$State, $Browser, $Page) {
    foreach ($key in @('level','experience','experienceLimit','totalStock')) {
        if ($null -ne $Page.$key) { $script:panelDetails[$key] = $Page.$key }
    }
    if ($null -ne $Page.chests) { $script:panelChests = $Page.chests }
    if ($null -ne $Page.packs) { $script:panelPacks = $Page.packs }
    if ($null -ne $Page.stock) { $script:panelStock = $Page.stock }
    $stamp = [DateTime]::UtcNow.ToString('o')
    if ($Page.marketVisible) {
        $script:panelMarket = [ordered]@{
            observedUtc = $stamp
            baseSeconds = $Page.baseSeconds
            shelfSeconds = $Page.shelfSeconds
            goldSeconds = $Page.goldSeconds
            goldLabel = $Page.goldLabel
        }
    }
    $display = "$State|$($Page.id)|$($Page.cardIndex)|$script:panelPacks|$script:panelStock|$script:panelChests|$script:workerSpeed|$script:workerNameMode"
    if ($display -eq $script:panelDisplay -and [DateTime]::UtcNow -lt $script:panelNextWrite) { return }
    $script:panelDisplay = $display
    $script:panelNextWrite = [DateTime]::UtcNow.AddSeconds(1)
    $browserId = if ($Browser) { $Browser.Process.Id } else { $null }
    $browserStart = if ($Browser) { try { $Browser.Process.StartTime.ToUniversalTime().ToString('o') } catch { $null } }
    $deadline = if ($RunUntilUtc) { $script:runDeadline.ToString('o') } else { $null }
    $payload = [ordered]@{
        state = if ($State -eq 'action' -and $Page.id -eq 'nextCard') { 'card' } else { $State }
        action = $Page.id
        speed = $script:workerSpeed
        nameMode = $script:workerNameMode
        details = $script:panelDetails
        cardIndex = $Page.cardIndex
        cardTotal = $Page.cardTotal
        updatedUtc = $stamp
        controllerVersion = '1.2.1'
        giftRequestId = $script:giftRequestId
        runnerPid = $PID
        browserPid = $browserId
        browserStartedUtc = $browserStart
        packs = $script:panelPacks
        stock = $script:panelStock
        chests = $script:panelChests
        market = $script:panelMarket
        collection = $script:panelCollection
        deadlineUtc = $deadline
        stopFile = $StopFile
    }
    $tempFile = "$script:panelStateFile.tmp"
    try {
        [IO.File]::WriteAllText($tempFile,($payload | ConvertTo-Json -Depth 4 -Compress),[Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($script:panelStateFile)) {
            [IO.File]::Replace($tempFile,$script:panelStateFile,[NullString]::Value)
        } else {
            [IO.File]::Move($tempFile,$script:panelStateFile)
        }
    } catch [IO.IOException] {
        # The panel can be reading the previous file. The next polling cycle will retry.
    }
}

function Start-Game {
    $script:runDeadline = if ($RunUntilUtc) {
        [DateTimeOffset]::Parse($RunUntilUtc, [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AssumeUniversal).UtcDateTime
    } else { [DateTime]::MaxValue }
    if (!(Test-GameRunActive)) { return }

    $chromePath = Find-Chrome
    $dataRoot = Get-ControllerDataPath $projectRoot $SaveSlot
    [IO.Directory]::CreateDirectory($dataRoot) | Out-Null
    $profile = Join-Path $dataRoot 'chrome-profile'
    $script:compileRoot = Join-Path $dataRoot 'temp'
    $script:logFile = Join-Path $dataRoot 'run.log'
    $script:panelStateFile = Join-Path $dataRoot 'status.json'
    $script:panelPacks = $null
    $script:panelStock = $null
    $script:panelChests = $null
    $script:panelMarket = $null
    $script:panelCollection = $null
    $script:nextCollectionScan = [DateTime]::MinValue
    $script:panelDetails = @{}
    $script:panelDisplay = ''
    $script:panelNextWrite = [DateTime]::MinValue
    $script:settingsFile = Join-Path $dataRoot 'settings.json'
    $script:lastOptionStamp = [DateTime]::MinValue
    $script:nextOptionRead = [DateTime]::MinValue
    $script:workerSpeed = 'fast'
    $script:workerNameMode = 'fictional'
    $script:workerFixedName = ''
    $script:drawLog = Join-Path $dataRoot 'pulls-verified.jsonl'
    $pauseRequest = Join-Path $dataRoot 'pause.request'
    $marketRequest = Join-Path $dataRoot 'market.request'
    $galleryRequest = Join-Path $dataRoot 'gallery.request'
    $script:giftRequestId = [guid]::NewGuid().ToString('N')
    $giftRequest = Join-Path $dataRoot "gift-$script:giftRequestId.request"
    $roundStartPacks = $null
    $roundLimitReached = $false
    $lockFile = Join-Path $dataRoot 'run.lock'
    try {
        $lock = [IO.File]::Open($lockFile, 'OpenOrCreate', 'ReadWrite', 'None')
    } catch [IO.IOException] {
        throw '无法锁定运行目录。若脚本已在运行，请使用原来的窗口。'
    }

    $browser = $null
    $keepAwake = $false
    try {
        $script:knownDraws = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        if ([IO.File]::Exists($script:drawLog)) {
            foreach ($line in (Get-Content -LiteralPath $script:drawLog -Tail 6000 -Encoding UTF8)) {
                try {
                    $record = $line | ConvertFrom-Json -ErrorAction Stop
                    if ($record.key) { [void]$script:knownDraws.Add([string]$record.key) }
                } catch [ArgumentException] { }
            }
        }
        Initialize-BrowserControl
        if (!$AllowSleep) {
            $keepAwake = [GameBrowser]::SetThreadExecutionState([uint32]2147483649) -ne 0
            if (!$keepAwake) { Write-GameLog 'Windows 未接受保持唤醒请求。' }
        }

        Write-GameLog '启动 1000 亿分之一。按 Ctrl+C 停止。'
        if ($RunUntilUtc) { Write-GameLog ("计划结束时间 {0:yyyy-MM-dd HH:mm:ss}。" -f $script:runDeadline.ToLocalTime()) }
        $statusText = @{
            dialog = '有未识别或暂不可操作的弹窗，暂停点击。'
            empty = '没有可用卡包，等待市场入口解锁。'
            cooldown = '市场冷却中，重置后自动领取。'
            paused = '已暂停自动抽卡。'
            gallery = '正在查看图鉴，返回主页后继续自动抽卡。'
            browse = '正在查看卡片，返回主页后继续自动抽卡。'
            chests = '正在结算升级宝箱。'
            nameRequired = '卡包需要姓名，等待自动填写或手动确认。'
            unknown = '当前不在已识别的开包界面，等待返回。'
            unavailable = '官网暂不可用，等待重试。'
            loading = '正在加载游戏。'
        }

        $virtualNames = @('林听岚','许星禾','周拾光','唐松远','顾月澄','江望川','沈星筠','宋秋寻')
        $virtualName = Get-Random -InputObject $virtualNames
        $failureDelay = 10
        $nextMarketCheck = [DateTime]::MinValue
        Update-WorkerOptions
        Write-PanelState 'loading' $null $null
        while (Test-GameRunActive) {
            try {
                $browser = [GameBrowser]::new($chromePath, $profile, $Visible.IsPresent)
                $session = Connect-GameTab $browser $gameUrl
                if ($Visible) {
                    Invoke-BrowserCommand $browser 'Emulation.setFocusEmulationEnabled' @{enabled = $true} $session | Out-Null
                }
                $navigationDelay = 30
                $nextNavigation = [DateTime]::UtcNow.AddSeconds($navigationDelay)
                $loadingSince = $null
                $lastStatus = ''
                $lastReport = [DateTime]::MinValue
                $clicked = ''
                $lastClick = [DateTime]::MinValue
                $activeSpeed = ''
                $strikes = 0
                $claimPending = $false
                $lastClaim = $null
                $chestsBefore = $null
                while (Test-GameRunActive) {
                    Update-WorkerOptions
                    if ($activeSpeed -ne $script:workerSpeed) {
                        $features = @()
                        if ($script:workerSpeed -eq 'fast') {
                            $features += @{name='prefers-reduced-motion';value='reduce'}
                        }
                        Invoke-BrowserCommand $browser 'Emulation.setEmulatedMedia' @{features=$features} $session | Out-Null
                        $activeSpeed = $script:workerSpeed
                        if ($activeSpeed -eq 'fast') { Write-GameLog '快速模式已启用，使用游戏自带的减少动画模式。' }
                    }
                    $fast = $activeSpeed -eq 'fast'
                    $fillName = switch ($script:workerNameMode) {
                        'fictional' { $virtualName }
                        'fixed' { $script:workerFixedName }
                        default { '' }
                    }
                    if ([IO.File]::Exists($giftRequest)) {
                        try {
                            $codes = @(Get-SharedGiftCodes ([IO.File]::ReadAllText($giftRequest)))
                            if ($codes.Count -and [IO.File]::Exists($pauseRequest)) {
                                Invoke-GameGiftBatch $browser $session $gameOrigin $pauseRequest $codes
                                $script:nextCollectionScan = [DateTime]::MinValue
                            }
                        } catch {
                            Write-GameLog '礼物处理已中止，请返回游戏主页并检查清单后重试。'
                        } finally {
                            [IO.File]::Delete($giftRequest)
                        }
                    }
                    $now = [DateTime]::UtcNow
                    $finishing = $MaxPacks -gt 0 -and $null -ne $roundStartPacks -and
                        $script:panelPacks -ge ($roundStartPacks + $MaxPacks)
                    $mode = if ([IO.File]::Exists($galleryRequest)) { 'gallery' }
                        elseif ([IO.File]::Exists($pauseRequest)) { 'paused' }
                        elseif ([IO.File]::Exists($marketRequest)) { 'market' }
                        elseif ($finishing) { 'finish' }
                        elseif ($now -ge $nextMarketCheck) { 'scan' }
                        else { '' }
                    $status = Get-GameState $browser $session $gameOrigin $claimPending '' $mode $fillName $script:workerPackPriority
                    if ($null -eq $roundStartPacks -and $null -ne $status.packs -and $status.state -notin 'loading','unavailable') {
                        $roundStartPacks = [int]$status.packs
                    }
                    if ($MaxPacks -gt 0 -and $null -ne $roundStartPacks -and $null -ne $status.packs -and
                        $status.packs -ge ($roundStartPacks + $MaxPacks) -and $mode -notin 'paused','finish') {
                        $mode = 'finish'
                        $status = Get-GameState $browser $session $gameOrigin $claimPending '' $mode $fillName $script:workerPackPriority
                    }
                    Save-CardDraw $status
                    if ($status.state -eq 'packLimit') {
                        Write-PanelState $status.state $browser $status
                        $roundLimitReached = $true
                        break
                    }
                    if ($status.state -eq 'cooldown' -and $now -ge $script:nextCollectionScan) {
                        $counts = Read-GameCollection $browser $session $gameOrigin
                        if ($counts) {
                            $script:panelCollection = $counts
                            $script:panelNextWrite = [DateTime]::MinValue
                            $script:nextCollectionScan = $now.AddMinutes(15)
                            Write-GameLog "已核对图鉴持有数，SSR $($counts.ssr) 张，UR $($counts.ur) 张。"
                        } else {
                            $script:nextCollectionScan = $now.AddSeconds(45)
                        }
                    }
                    Write-PanelState $status.state $browser $status
                    if ($null -ne $chestsBefore -and $null -ne $status.chests -and
                        $status.state -ne 'chests' -and $status.chests -lt $chestsBefore) {
                        Write-GameLog "已领取 $($chestsBefore - $status.chests) 个升级宝箱。"
                        $chestsBefore = $null
                    }
                    if ($status.marketVisible) {
                        $nextMarketCheck = $now.AddSeconds(90)
                        if ($mode -eq 'market') { [IO.File]::Delete($marketRequest) }
                    }
                    if ($mode -eq 'gallery' -and $status.state -eq 'gallery') { [IO.File]::Delete($galleryRequest) }
                    if ($lastClaim -and $status.marketVisible) {
                        if ($status.claimed -contains $lastClaim.id -or $status.stock -gt $lastClaim.stock) {
                            Write-GameLog "已领取 $($lastClaim.offer)。"
                            $lastClaim = $null
                        }
                    }
                    if ($status.state -eq 'loading') {
                        if ($null -eq $loadingSince) { $loadingSince = $now }
                    } else {
                        $loadingSince = $null
                    }
                    $loadTimedOut = $null -ne $loadingSince -and ($now - $loadingSince).TotalSeconds -ge 45
                    if (($status.state -eq 'unavailable' -or $loadTimedOut) -and $now -ge $nextNavigation) {
                        if ($loadTimedOut) {
                            Write-GameLog '游戏页面加载超时，正在重新加载。'
                            Invoke-BrowserCommand $browser 'Page.stopLoading' @{} $session | Out-Null
                        }
                        Invoke-BrowserCommand $browser 'Page.navigate' @{url = $gameUrl} $session | Out-Null
                        $loadingSince = $null
                        $navigationDelay = [Math]::Min($navigationDelay * 2, 300)
                        $nextNavigation = $now.AddSeconds($navigationDelay)
                    }

                    if ($status.state -eq 'action') {
                        $failureDelay = 10
                        $navigationDelay = 30
                        $nextNavigation = $now.AddSeconds($navigationDelay)
                        $actionKey = "$($status.id)|$($status.packs)|$($status.stock)|$($status.cardToken)"
                        if ($actionKey -ne $clicked) {
                            $strikes = 0
                        } elseif ($fast -and ($now - $lastClick).TotalMilliseconds -lt 1450) {
                            Wait-GameDelay 170
                            continue
                        }
                        if ($strikes -ge 3) {
                            Write-GameLog "操作 $($status.id) 未推进游戏进度，等待 60 秒后复查。"
                            Write-PanelState 'stalled' $browser $status
                            Wait-GameDelay 60000
                            $strikes = 0
                            continue
                        }

                        if (!(Test-GameRunActive)) { break }
                        if ([IO.File]::Exists($pauseRequest) -and $mode -ne 'gallery') { continue }
                        $clickedState = Get-GameState $browser $session $gameOrigin $claimPending $status.id $mode $fillName $script:workerPackPriority
                        if (!$clickedState.clicked) {
                            Wait-GameDelay 1000
                            continue
                        }
                        if ($status.id -eq 'submitPastName') {
                            Write-GameLog '已按控制台设置填写卡包姓名。'
                            $virtualName = Get-Random -InputObject $virtualNames
                        }
                        if ($status.id -eq 'openChest' -and $null -eq $chestsBefore) {
                            $chestsBefore = $status.chests
                        }
                        if ($status.offer) {
                            $claimPending = $true
                            $lastClaim = $status
                        }
                        if ($status.id -eq 'homeButton') { $claimPending = $false }
                        $clicked = $actionKey
                        $lastClick = [DateTime]::UtcNow
                        $strikes++
                        if ($now -ge $lastReport.AddMinutes(1) -or $lastStatus -eq 'unavailable') {
                            $opened = if ($null -eq $status.packs) { '尚未显示' } else { $status.packs }
                            Write-GameLog "运行中。累计开包 $opened。"
                            $lastReport = $now
                        }
                        $lastStatus = 'action'
                        Wait-GameDelay $(if ($fast) { 340 } else { 1700 })
                    } else {
                        if ($lastStatus -ne $status.state -and $statusText.ContainsKey($status.state)) {
                            $message = $statusText[$status.state]
                            if ($status.remaining) { $message += " 剩余 $($status.remaining)。" }
                            Write-GameLog $message
                        }
                        $lastStatus = $status.state
                        $delay = if ($fast -and $status.state -eq 'transition') { 170 }
                            elseif ($fast -and $status.state -eq 'chests') { 350 }
                            elseif ($fast -and $status.state -eq 'cooldown') { 1400 }
                            elseif ($status.state -in 'transition','chests') { 1200 }
                            else { 5000 }
                        Wait-GameDelay $delay
                    }
                }
            } catch {
                Write-GameLog "浏览器中断。$($_.Exception.GetBaseException().Message) $failureDelay 秒后恢复。"
                Write-PanelState 'recovering' $null $null
            } finally {
                Close-GameBrowser $browser
                $browser = $null
            }
            if ($roundLimitReached) { break }
            Wait-GameDelay ($failureDelay * 1000)
            $failureDelay = [Math]::Min($failureDelay * 2, 300)
        }
        Write-PanelState 'stopped' $null $null
        if ($StopFile -and [IO.File]::Exists($StopFile)) {
            Write-GameLog '收到主动停止请求，游戏已安全退出。'
        } elseif ($roundLimitReached) {
            Write-GameLog "已达到本轮 $MaxPacks 包上限，游戏已安全退出。"
        } elseif ($RunUntilUtc) {
            Write-GameLog '已到计划结束时间，游戏已安全退出。'
        }
    } finally {
        [IO.File]::Delete($giftRequest)
        if ($keepAwake) { [GameBrowser]::SetThreadExecutionState([uint32]2147483648) | Out-Null }
        $lock.Dispose()
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    try { Start-Game } catch {
        Write-Host $_.Exception.GetBaseException().Message
        exit 1
    }
}
