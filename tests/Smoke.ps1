[CmdletBinding()]
param([string]$Scratch = [IO.Path]::GetTempPath())

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
. (Join-Path $project 'Run-100BCards.ps1') -AllowSleep
$testParent = (Resolve-Path -LiteralPath $Scratch).Path
$testRoot = Join-Path $testParent ('100BCards-smoke-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($testRoot) | Out-Null
$script:compileRoot = Join-Path $testRoot 'compiler'
$profile = Join-Path $testRoot 'chrome'
$fixture = Join-Path $testRoot 'game.html'
$markup = @'
<!doctype html>
<meta charset="utf-8"><title>Local controller smoke test</title>
<section id="homeView">
  <span id="homeCount">已开启 0 包</span><b id="pileCount">×0</b><b id="levelNum">12 级</b><div id="levelBar"><i class="on"></i><i></i></div>
  <button id="levelChest" aria-label="宝箱">奖励<i id="chestBadge">3</i></button>
  <button id="pouch" aria-label="点击开包，或向右拖动封口">开包</button>
</section>
<section id="marketView" hidden>
  <button data-free>免费领取</button><span id="freeTimer">10级可免费领取</span>
  <div class="offer"><span class="offer-name">测试货架包</span><button data-claim="0">领取</button></div>
  <div class="offer"><span class="offer-name">需要付费</span><span class="price">¥99</span><button data-claim="1">领取</button></div>
  <button data-base>免费领取</button><span id="baseTimer"></span><span id="marketTimer">货架重置 00:10:00</span>
</section>
<section id="resultView" hidden>
  <span id="resultBackLabel">返回开包</span><div id="step"></div>
  <div id="cardStage" class="card-stage lit SSR"><article id="personCard">
    <span class="rarity" style="--chip:linear-gradient(#e0ab3a,#f9dc7c);background:#e0ab3a">SSR</span>
    <h2>模拟卡牌</h2><div id="serial">NO. 1000</div>
  </article></div>
  <button id="againButton">下一张</button>
</section>
<section id="binderView" hidden>
  <button id="allTab" aria-pressed="true">全部</button><button id="favoritesTab" aria-pressed="false">已收藏</button>
  <div id="tierFilter"><button data-tier="3" aria-pressed="false">SSR</button><button data-tier="4" aria-pressed="false">UR</button></div>
  <div id="binderList"></div><nav id="binderPager" hidden></nav>
</section>
<dialog id="dialog"><input id="pastInput" maxlength="20"><button type="button" data-past>确定</button></dialog>
<button id="marketButton">市场</button><button id="binderButton">图鉴</button><button id="homeButton">主页</button>
<script>
const a = (id) => document.getElementById(id);
let stock = 0;
let index = 1;
let currentTier = 0;
let currentPage = 1;
let nameEntered = '';
const rareCounts = {3:23,4:4};
function renderCollection() {
  for (const b of a('tierFilter').querySelectorAll('button')) {
    b.setAttribute('aria-pressed', String(Number(b.dataset.tier) === currentTier));
  }
  const total = rareCounts[currentTier] || 0;
  const pages = Math.max(1, Math.ceil(total/20));
  const shown = Math.min(20,total-(currentPage-1)*20);
  a('binderList').innerHTML = Array.from({length:shown},(_,i) =>
    '<article class="binder-card"><button class="binder-open" data-person="' + (i+1) + ':1">卡牌</button></article>'
  ).join('');
  const pager = a('binderPager');
  pager.hidden = pages < 2;
  pager.innerHTML = '<button data-page="-1" aria-label="上一页"' + (currentPage>1?'':' disabled') +
    '>前</button><span>' + currentPage + ' / ' + pages + '</span><button data-page="1" aria-label="下一页"' +
    (currentPage<pages?'':' disabled') + '>后</button>';
}
a('tierFilter').onclick = (event) => {
  const tier = Number(event.target.dataset.tier);
  currentTier = currentTier === tier ? 0 : tier;
  currentPage = 1;
  renderCollection();
};
a('binderPager').onclick = (event) => {
  const direction = Number(event.target.dataset.page);
  if (direction) { currentPage += direction; renderCollection(); }
};
document.querySelector('[data-past]').onclick = () => {
  nameEntered = a('pastInput').value;
  a('dialog').close();
};
function update() {
  a('pileCount').textContent = '×' + stock;
}
function show(page) {
  for (const name of ['home','result','market','binder']) a(name + 'View').hidden = name !== page;
}
a('levelChest').onclick = () => { a('chestBadge').hidden = true; stock += 3; update(); };
a('marketButton').onclick = () => show('market');
a('homeButton').onclick = () => show('home');
a('binderButton').onclick = () => { show('binder'); renderCollection(); };
for (const selector of ['[data-free]', '[data-base]', '[data-claim="0"]']) {
  const button = document.querySelector(selector);
  button.onclick = () => { button.disabled = true; button.textContent = '已领取'; stock++; update(); };
}
function face() {
  a('step').textContent = index + ' / 5';
  a('serial').textContent = 'NO. ' + (1000+index);
  a('againButton').textContent = index < 5 ? '下一张' : '返回开包';
}
a('pouch').onclick = () => {
  if (stock < 1) return;
  if (!nameEntered) { a('dialog').showModal(); return; }
  stock--;
  a('homeCount').textContent = '已开启 1 包';
  update();
  face();
  show('result');
};
a('againButton').onclick = () => {
  if (index === 5) show('home');
  else { index++; face(); }
};
</script>
'@
[IO.File]::WriteAllText($fixture,$markup,[Text.Encoding]::UTF8)

function Read-State([string]$Mode = '',[string]$Click = '',[string]$Fill = '') {
    Get-GameState $browser $session 'file://' $false $Click $Mode $Fill
}

function Assert-Action([string]$Expected, [string]$Mode = '') {
    $state = Read-State $Mode
    if ($state.id -ne $Expected) { throw "Expected $Expected, got $($state | ConvertTo-Json -Compress)." }
    $result = Read-State $Mode $Expected
    if (!$result.clicked) { throw "Browser did not invoke $Expected." }
}

$browser = $null
try {
    Initialize-BrowserControl
    $browser = [GameBrowser]::new((Find-Chrome),$profile,$false)
    $session = Connect-GameTab $browser ([uri]$fixture).AbsoluteUri
    $ready = [DateTime]::UtcNow.AddSeconds(8)
    while ((Read-State).state -in 'loading','unavailable' -and [DateTime]::UtcNow -lt $ready) {
        Start-Sleep -Milliseconds 150
    }

    if ((Read-State 'paused').state -ne 'paused') { throw 'Pause guard failed.' }
    Assert-Action 'openChest'
    if ((Read-State).chests -ne 0 -or (Read-State).stock -ne 3) { throw 'Chest stock was not applied.' }
    Assert-Action 'marketButton' 'market'
    foreach ($offer in @('claimGold','claimShelf:0','claimBase')) { Assert-Action $offer }
    $counts = Read-GameCollection $browser $session 'file://'
    if ($counts.ssr -ne 23 -or $counts.ur -ne 4) { throw 'Collection holdings or pagination were counted incorrectly.' }
    Assert-Action 'homeButton'
    Invoke-BrowserCommand $browser 'Emulation.setEmulatedMedia' @{
        features = @(@{name='prefers-reduced-motion';value='reduce'})
    } $session | Out-Null
    $motion = Invoke-BrowserCommand $browser 'Runtime.evaluate' @{
        expression = "matchMedia('(prefers-reduced-motion: reduce)').matches";returnByValue=$true
    } $session
    if (!$motion.result.value) { throw 'Fast-mode reduced motion was not applied.' }

    Assert-Action 'pouch'
    if ((Read-State).state -ne 'nameRequired') { throw 'Name prompt did not wait for input.' }
    if (!(Read-State '' 'submitPastName' '虚构测试名').clicked) { throw 'The name prompt did not accept the configured name.' }
    Assert-Action 'pouch'
    for ($card = 1; $card -lt 5; $card++) {
        $state = Read-State
        if ($state.cardIndex -ne $card -or $state.cardTotal -ne 5 -or $state.loot.rarity -ne 'SSR' -or !$state.loot.colors) {
            throw "Card or color not recorded on position $card."
        }
        Assert-Action 'nextCard'
    }
    Assert-Action 'againButton'
    Invoke-BrowserCommand $browser 'Runtime.evaluate' @{
        expression="a('resultBackLabel').textContent='返回图鉴'; show('result');"
    } $session | Out-Null
    $oldCard = Read-State
    if ($oldCard.state -ne 'gallery' -or $oldCard.loot) { throw 'A collection card was treated as a new draw.' }
    Invoke-BrowserCommand $browser 'Runtime.evaluate' @{
        expression="a('resultBackLabel').textContent='返回'; show('result');"
    } $session | Out-Null
    $gift = Read-State
    if ($gift.state -ne 'browse' -or $gift.loot) { throw 'A gift view was treated as a new draw.' }
    Assert-Action 'binderButton' 'gallery'
    if ((Read-State).state -ne 'gallery') { throw 'The controller did not remain inactive in the collection.' }
    if ((Get-GameState $browser $session 'https://100bcards.com').state -ne 'unavailable') {
        throw 'The foreign origin was not rejected.'
    }
    'PASS: pause, chest, free market, exact collection counts, fast motion, name fill, 5-card pack, colors, gallery provenance and origin isolation.'
} finally {
    if ($browser) { Close-GameBrowser $browser }
    $resolved = (Resolve-Path -LiteralPath $testRoot).Path
    if ((Split-Path -Parent $resolved) -ne $testParent -or (Split-Path -Leaf $resolved) -notmatch '^100BCards-smoke-[a-f0-9]+$') {
        throw 'Unexpected smoke-test directory.'
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction SilentlyContinue
}
