<?php
/**
 * tests/trading/unit.php — offline unit tests of the trading plugin core.
 *
 * No framework (harness.php). No network: venues are fakes and HTTP goes
 * through a recording transport. Sections: decimal, msgpack, crypto (official
 * SDK vectors), config, risk, engine, binance wire, hyperliquid wire, http,
 * journal and cache, state.
 *
 * Usage: php tests/trading/unit.php   Exit: 0 all passed, 1 failure.
 */
namespace Trading\Tests;

use Trading\{Dec, Msgpack, Keccak, HlSigner, Secp256k1, Config, Risk, State, Http, Cache, Binance, Hyperliquid, Engine, Venue, RuleViolation, TradingError, Journal, JournaledVenue};

$src = dirname(__DIR__, 2).'/plugins/trading/src';
require __DIR__.'/harness.php';
foreach (require $src.'/manifest.php' as $file)
	require $src.'/'.$file;
date_default_timezone_set('UTC');

$t = new Harness();
$work = sys_get_temp_dir().'/trading-unit-'.getmypid();
register_shutdown_function(function () use ($work) {
	if (!is_dir($work))
		return;
	$it = new \RecursiveIteratorIterator(new \RecursiveDirectoryIterator($work, \FilesystemIterator::SKIP_DOTS), \RecursiveIteratorIterator::CHILD_FIRST);
	foreach ($it as $f)
		$f->isDir() ? @rmdir($f->getPathname()) : @unlink($f->getPathname());
	@rmdir($work);
});

/** Expect $fn to throw $class (optionally with a message fragment). */
function throws(Harness $t, callable $fn, string $class, string $text, ?string $fragment = null): void {
	$t->throws($fn, $class, $text, $fragment);
}

// ---- decimal -----------------------------------------------------------------
$t->expect(Dec::of('0010.500') === '10.5', 'Dec::of normalizes');
$t->expect(Dec::of(65000.12) === '65000.12', 'Dec::of float uses the shortest round-trip form');
$t->expect(Dec::of(1.5e-7) === '0.00000015', 'Dec::of expands float exponents');
$t->expect(Dec::of('-0.000') === '0', 'Dec::of negative zero is 0');
throws($t, fn() => Dec::of('1e5'), TradingError::class, 'Dec::of refuses exponent strings');
throws($t, fn() => Dec::scaled('0.0000000000000000001'), TradingError::class, 'Dec refuses more than 18 decimals');
$t->expect(Dec::add('0.1', '0.2') === '0.3', 'Dec::add is exact');
$t->expect(Dec::sub('1', '1.0001') === '-0.0001', 'Dec::sub sign');
$t->expect(Dec::mul('1.5', '-2') === '-3', 'Dec::mul');
$t->expect(Dec::div('1', '3') === '0.333333333333333333', 'Dec::div truncates at 18 decimals');
throws($t, fn() => Dec::div('1', '0'), TradingError::class, 'Dec::div by zero');
$t->expect(Dec::floorStep('1.23456', '0.001') === '1.234', 'floorStep never rounds up');
$t->expect(Dec::floorStep('-1.23456', '0.001') === '-1.234', 'floorStep toward zero for negatives');
$t->expect(Dec::roundStep('100.05', '0.1') === '100.1', 'roundStep half away from zero');
$t->expect(Dec::ceilStep('0.0071', '0.001') === '0.008', 'ceilStep');
$t->expect(Dec::isMultiple('0.009', '0.003') && !Dec::isMultiple('0.01', '0.003'), 'isMultiple');
$t->expect(Dec::fixed('1.5', 3) === '1.500', 'fixed pads');
throws($t, fn() => Dec::fixed('1.2345', 2), TradingError::class, 'fixed refuses silent precision loss');

// ---- msgpack (Python msgpack.packb byte layout) ------------------------------
$hex = fn($v) => bin2hex(Msgpack::pack($v));
$t->expect($hex(127) === '7f' && $hex(128) === 'cc80' && $hex(256) === 'cd0100' && $hex(65536) === 'ce00010000', 'msgpack positive int widths');
$t->expect($hex(100000000000) === 'cf000000174876e800', 'msgpack uint64');
$t->expect($hex(-1) === 'ff' && $hex(-33) === 'd0df' && $hex(-129) === 'd1ff7f', 'msgpack negative int widths');
$t->expect($hex(str_repeat('a', 32)) === 'd920'.str_repeat('61', 32), 'msgpack str8 from 32 bytes');
$t->expect($hex([]) === '90' && $hex((object)[]) === '80', 'msgpack empty array vs empty map');
$t->expect($hex(['b' => 1, 'a' => 2]) === '82a16201a16102', 'msgpack map keeps insertion order');
$t->expect($hex([null, true, false]) === '93c0c3c2', 'msgpack nil/true/false');

// ---- crypto: official vectors ------------------------------------------------
$t->expect(Keccak::hex('') === 'c5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470', 'keccak256 empty');
$t->expect(Secp256k1::address(str_pad("\x01", 32, "\0", STR_PAD_LEFT)) === '0x7e5f4552091a69125d5dfcb7b8c2659029395bdf', 'secp256k1 address of key 1');
$key = HlSigner::keyBytes('0x0123456789012345678901234567890123456789012345678901234567890123');
$o = ['a' => 4, 'b' => true, 'p' => HlSigner::wire('1670.1'), 's' => HlSigner::wire('0.0147'), 'r' => false, 't' => ['limit' => ['tif' => 'Ioc']]];
$t->expect(bin2hex(HlSigner::actionHash(['type' => 'order', 'orders' => [$o], 'grouping' => 'na'], 1677777606040)) === '0fcbeda5ae3c4950a548021552a4fea2226858c4453571bf3f24ba017eac2908', 'hyperliquid connectionId vector');
$norm = fn($h) => gmp_strval(gmp_init(substr($h, 2), 16), 16);
$vec = function (string $label, $action, ?string $vault, array $want) use ($t, $key, $norm) {
	foreach (['mainnet' => true, 'testnet' => false] as $net => $main) {
		$s = HlSigner::signL1($action, $key, 0, $main, $vault);
		[$r, $ss, $v] = $want[$net];
		$t->expect($norm($s['r']) === $norm($r) && $norm($s['s']) === $norm($ss) && $s['v'] === $v, "hyperliquid signature vector: $label $net");
	}
};
$dummy = ['type' => 'dummy', 'num' => 100000000000];
$vec('dummy', $dummy, null, ['mainnet' => ['0x53749d5b30552aeb2fca34b530185976545bb22d0b3ce6f62e31be961a59298', '0x755c40ba9bf05223521753995abb2f73ab3229be8ec921f350cb447e384d8ed8', 27], 'testnet' => ['0x542af61ef1f429707e3c76c5293c80d01f74ef853e34b76efffcb57e574f9510', '0x17b8b32f086e8cdede991f1e2c529f5dd5297cbe8128500e00cbaf766204a613', 28]]);
$o1 = ['a' => 1, 'b' => true, 'p' => '100', 's' => '100', 'r' => false, 't' => ['limit' => ['tif' => 'Gtc']]];
$vec('order', ['type' => 'order', 'orders' => [$o1], 'grouping' => 'na'], null, ['mainnet' => ['0xd65369825a9df5d80099e513cce430311d7d26ddf477f5b3a33d2806b100d78e', '0x2b54116ff64054968aa237c20ca9ff68000f977c93289157748a3162b6ea940e', 28], 'testnet' => ['0x82b2ba28e76b3d761093aaded1b1cdad4960b3af30212b343fb2e6cdfa4e3d54', '0x6b53878fc99d26047f4d7e8c90eb98955a109f44209163f52d8dc4278cbbd9f5', 27]]);
$vec('order+cloid', ['type' => 'order', 'orders' => [$o1 + ['c' => '0x00000000000000000000000000000001']], 'grouping' => 'na'], null, ['mainnet' => ['0x41ae18e8239a56cacbc5dad94d45d0b747e5da11ad564077fcac71277a946e3', '0x3c61f667e747404fe7eea8f90ab0e76cc12ce60270438b2058324681a00116da', 27], 'testnet' => ['0xeba0664bed2676fc4e5a743bf89e5c7501aa6d870bdb9446e122c9466c5cd16d', '0x7f3e74825c9114bc59086f1eebea2928c190fdfbfde144827cb02b85bbe90988', 28]]);
$vec('dummy+vault', $dummy, '0x1719884eb866cb12b2287399b15f7db5e7d775ea', ['mainnet' => ['0x3c548db75e479f8012acf3000ca3a6b05606bc2ec0c29c50c515066a326239', '0x4d402be7396ce74fbba3795769cda45aec00dc3125a984f2a9f23177b190da2c', 28], 'testnet' => ['0xe281d2fb5c6e25ca01601f878e4d69c965bb598b88fac58e475dd1f5e56c362b', '0x7ddad27e9a238d045c035bc606349d075d5c5cd00a6cd1da23ab5c39d4ef0f60', 27]]);
$o2 = ['a' => 1, 'b' => true, 'p' => '100', 's' => '100', 'r' => false, 't' => ['trigger' => ['isMarket' => true, 'triggerPx' => '103', 'tpsl' => 'sl']]];
$vec('tpsl', ['type' => 'order', 'orders' => [$o2], 'grouping' => 'na'], null, ['mainnet' => ['0x98343f2b5ae8e26bb2587daad3863bc70d8792b09af1841b6fdd530a2065a3f9', '0x6b5bb6bb0633b710aa22b721dd9dee6d083646a5f8e581a20b545be6c1feb405', 27], 'testnet' => ['0x971c554d917c44e0e1b6cc45d8f9404f32172a9d3b3566262347d0302896a2e4', '0x206257b104788f80450f8e786c329daa589aa0b32ba96948201ae556d5637eac', 28]]);
throws($t, fn() => HlSigner::wire('0.000000001'), TradingError::class, 'hyperliquid wire refuses more than 8 decimals');
$t->expect(HlSigner::wire('1670.10') === '1670.1', 'hyperliquid wire strips trailing zeros');

// ---- config ------------------------------------------------------------------
$presets = dirname(__DIR__, 2).'/plugins/trading/presets';
$noob = Config::load("$presets/noob.json");
$expert = Config::load("$presets/expert.json");
$t->expect($noob['profile'] === 'noob' && $expert['profile'] === 'expert', 'both presets are valid');
$bad = function (array $patch, string $label, string $fragment) use ($t, $expert) {
	throws($t, fn() => Config::validate(array_replace_recursive($expert, $patch)), RuleViolation::class, "config refuses: $label", $fragment);
};
$bad(['leverage' => ['max' => 50]], 'leverage above the hard limit', 'leverage.max');
$bad(['risk' => ['per_trade_pct' => 5]], 'per-trade risk above 2%', 'per_trade_pct');
$bad(['mode' => 'auto'], 'auto mode without envelope', 'requires an envelope');
$bad(['plan' => ['tp_weights' => [50, 40]]], 'take-profit weights not summing to 100', 'tp_weights');
$bad(['evil' => 1], 'unknown key', "unknown key 'evil'");
$bad(['venue' => ['name' => 'hyperliquid', 'account' => '0x'.str_repeat('1', 40)]], 'native trailing on hyperliquid', 'no native trailing');
$bad(['risk' => ['max_same_direction' => 9, 'max_positions' => 4]], 'same-direction cap above position cap', 'max_same_direction');
$bad(['symbols' => ['btc/usdt']], 'malformed symbol', 'invalid symbol');

// ---- risk --------------------------------------------------------------------
$market = ['tick' => '0.01', 'step' => '0.001', 'min_qty' => '0.001', 'min_notional' => '20', 'max_leverage' => 50, 'mmr' => '0.005'];
$acct = ['equity' => '1000', 'positions' => [], 'open_entries' => []];
$now = 1_800_000_000;
$plan = ['id' => 'p1', 'symbol' => 'ETHUSDT', 'side' => 'long', 'entries' => ['3000', '2990'], 'stop' => '2940', 'take_profits' => ['3060', '3120', '3200'], 'created_at' => $now];
$x = Risk::validatePlan($expert, $plan, $market, $acct, [], $now);
$t->expect($x['risk_amount'] === '10' && Dec::cmp($x['max_loss'], '10') <= 0, 'risk: max loss never exceeds 1% of equity');
$t->expect($x['quantity'] === '0.18' && $x['stop']['qty'] === '0.18', 'risk: hard stop covers the whole position');
$sum = array_reduce($x['take_profits'], fn($s, $l) => Dec::add($s, $l['qty']), '0');
$t->expect($sum === $x['quantity'], 'risk: take-profit quantities sum exactly to the position');
$t->expect($x['leverage'] === 3, 'risk: config default leverage applied');
$y = Risk::validatePlan($expert, ['stop' => '2700', 'take_profits' => ['3100', '3200', '3300']] + $plan, $market, $acct, [], $now);
$t->expect($y['leverage'] <= floor(1 / (2 * 0.0983)), 'risk: leverage <= 1/(2 x stop distance)');
$t->expect((1 / $y['leverage'] - 0.005) >= 2 * ($y['stop_distance_pct'] / 100), 'risk: liquidation at least 2x the stop distance away');
throws($t, fn() => Risk::validatePlan($expert, $plan, ['min_notional' => '500'] + $market, $acct, [], $now), RuleViolation::class, 'risk: below venue minimum is refused, not inflated', 'refused rather than increasing the risk');
throws($t, fn() => Risk::validatePlan($expert, ['stop' => '3050'] + $plan, $market, $acct, [], $now), RuleViolation::class, 'risk: stop on the winning side refused', 'losing side');
throws($t, fn() => Risk::validatePlan($expert, ['take_profits' => ['3060', '3050', '3200']] + $plan, $market, $acct, [], $now), RuleViolation::class, 'risk: unordered take-profits refused', 'strictly');
throws($t, fn() => Risk::validatePlan($expert, ['symbol' => 'DOGEUSDT'] + $plan, $market, $acct, [], $now), RuleViolation::class, 'risk: symbol outside whitelist refused', 'whitelist');
throws($t, fn() => Risk::validatePlan($expert, $plan, $market, $acct, [], $now + 301 * 60), RuleViolation::class, 'risk: expired plan refused', 'expired');
throws($t, fn() => Risk::validatePlan($expert, $plan, $market, ['positions' => [['symbol' => 'ETHUSDT', 'side' => 'long', 'size' => '1']]] + $acct, [], $now), RuleViolation::class, 'risk: duplicate position refused', 'already open');
$four = array_map(fn($s) => ['symbol' => $s, 'side' => 'short', 'size' => '1'], ['A1', 'A2', 'A3', 'A4']);
throws($t, fn() => Risk::validatePlan($expert, $plan, $market, ['positions' => $four] + $acct, [], $now), RuleViolation::class, 'risk: max positions enforced', 'Maximum concurrent');
throws($t, fn() => Risk::validatePlan($expert, $plan, $market, $acct, ['governor' => ['kill' => true]], $now), RuleViolation::class, 'governor: kill switch blocks entries', 'Kill switch');
throws($t, fn() => Risk::validatePlan($expert, $plan, $market, $acct, ['governor' => ['day' => gmdate('Y-m-d', $now), 'realized_pnl' => '-40']], $now), RuleViolation::class, 'governor: daily loss limit', 'Daily loss');
throws($t, fn() => Risk::validatePlan($expert, $plan, $market, $acct, ['governor' => ['cooldown_until' => $now + 60]], $now), RuleViolation::class, 'governor: losing-streak cooldown', 'Circuit breaker');
$st = [];
foreach (['-1', '-1', '-1'] as $pnl)
	$st = Risk::recordClose($expert, $st, $pnl, '990', $now);
$t->expect(($st['governor']['cooldown_until'] ?? 0) === $now + 180 * 60, 'governor: 3 losses start the cooldown');
$d = Risk::trackDay([], '1000', $now);
$d = Risk::trackDay($d, '985.5', $now + 60);
$t->expect($d['governor']['realized_pnl'] === '-14.5', 'governor: daily realized PnL = balance minus the day-start balance');
$d = Risk::trackDay($d, '985.5', $now + 86400);
$t->expect($d['governor']['realized_pnl'] === '0', 'governor: daily PnL restarts at the next UTC day');
// Envelope (noob): basis capped, arming required, floor halts
$hlMarket = ['tick' => '0.1', 'step' => '0.0001', 'min_qty' => '0.0001', 'min_notional' => '10', 'max_leverage' => 25, 'mmr' => '0.02'];
$np = ['id' => 'n1', 'symbol' => 'ETH', 'side' => 'long', 'entries' => ['1380'], 'stop' => '1352', 'take_profits' => ['1414', '1440'], 'created_at' => $now];
throws($t, fn() => Risk::validatePlan($noob, $np, $hlMarket, ['equity' => '100'] + $acct, [], $now), RuleViolation::class, 'envelope: not armed = no trade', 'not armed');
$armed = ['governor' => ['armed' => true]];
$z = Risk::validatePlan($noob, $np, $hlMarket, ['equity' => '5000'] + $acct, $armed, $now);
$t->expect($z['basis'] === '100' && $z['risk_amount'] === '1', 'envelope: sizing basis capped at the envelope, even with more equity');
throws($t, fn() => Risk::validatePlan($noob, $np, $hlMarket, ['equity' => '50'] + $acct, $armed, $now), RuleViolation::class, 'envelope: floor reached halts trading', 'floor');
$st = Risk::recordClose($noob, $armed, '-51', '49', $now);
$t->expect(!empty($st['governor']['halted']), 'envelope: closing below the floor sets the halt flag');

// ---- engine (fake venue) -----------------------------------------------------
final class FakeVenue implements Venue {
	public array $calls = [];
	public array $positions = [];
	public array $orders = [];
	public string $equity = '1000';
	public ?string $balance = null;
	public int $failEntryAt = 0;
	private int $entries = 0;
	private int $seq = 0;
	function __construct(public array $rules, public bool $trailing = true) {}
	function name(): string { return 'fake'; }
	function serverTime(): int { return 0; }
	function rules(string $s, ?string $ref = null): array { return $this->rules; }
	function mid(string $s): string { return '3000'; }
	function account(): array {
		return ['equity' => $this->equity, 'balance' => $this->balance ?? $this->equity, 'positions' => array_values($this->positions),
			'open_entries' => array_values(array_unique(array_column(array_filter($this->orders, fn($o) => $o['kind'] === 'entry'), 'symbol')))];
	}
	function openOrders(?string $s = null): array { return array_values(array_filter($this->orders, fn($o) => $s === null || $o['symbol'] === $s)); }
	function prepare(string $s, int $l): void { $this->calls[] = "prepare $s $l"; }
	private function add(string $kind, string $s, string $side, string $px, string $q): array {
		$id = (string)++$this->seq;
		$this->orders[$id] = ['id' => $id, 'symbol' => $s, 'kind' => $kind, 'side' => $side, 'price' => $px, 'qty' => $q, 'algo' => $kind !== 'entry'];
		$this->calls[] = "place $kind $s $px $q";
		return $this->orders[$id];
	}
	function placeEntry(string $s, string $side, string $px, string $q, string $c): array { if ($this->failEntryAt && ++$this->entries === $this->failEntryAt) throw new \Trading\VenueError('injected failure'); return $this->add('entry', $s, $side, $px, $q); }
	function placeStop(string $s, string $ps, string $px, string $q, string $c): array { return $this->add('stop', $s, $ps === 'long' ? 'sell' : 'buy', $px, $q); }
	function placeTakeProfit(string $s, string $ps, string $px, string $q, string $c): array { return $this->add('tp', $s, $ps === 'long' ? 'sell' : 'buy', $px, $q); }
	function placeTrailing(string $s, string $ps, string $cb, string $q, string $c): array { return $this->add('trailing', $s, $ps === 'long' ? 'sell' : 'buy', $cb, $q); }
	function cancel(string $s, array $o): void { unset($this->orders[$o['id']]); $this->calls[] = "cancel {$o['kind']} $s"; }
	function cancelAll(string $s): void { foreach ($this->orders as $id => $o) if ($o['symbol'] === $s) unset($this->orders[$id]); $this->calls[] = "cancelAll $s"; }
	function closePosition(string $s, string $ps, string $q): array { unset($this->positions[$s]); $this->calls[] = "close $s $q"; return []; }
	function hasNativeTrailing(): bool { return $this->trailing; }
}
@mkdir($work, 0700, true);
$clock = $now;
$venue = new FakeVenue($market);
$state = new State($work, 'engine');
$engine = new Engine($expert, $venue, $state, function () use (&$clock) { return $clock; });
$r = $engine->execute($plan);
$t->expect(count(array_filter($venue->calls, fn($c) => str_starts_with($c, 'place entry'))) === 2 && $venue->calls[0] === 'prepare ETHUSDT 3', 'engine: execute pins leverage then places both entries');
$t->expect(($state->read()['plans']['p1']['status'] ?? '') === 'entry_pending', 'engine: plan persisted as entry_pending');
throws($t, fn() => $engine->execute(['id' => 'p2'] + $plan), RuleViolation::class, 'engine: pending entries on the symbol block a second plan', 'already pending');
// Partial fill: only the first entry filled (0.09)
$venue->positions['ETHUSDT'] = ['symbol' => 'ETHUSDT', 'side' => 'long', 'size' => '0.09', 'entry_price' => '3000'];
foreach ($venue->orders as $id => $o) if ($o['price'] === '3000') unset($venue->orders[$id]);
$venue->calls = [];
$engine->surveil();
$stops = array_values(array_filter($venue->orders, fn($o) => $o['kind'] === 'stop'));
$tps = array_values(array_filter($venue->orders, fn($o) => $o['kind'] === 'tp'));
$t->expect(count($stops) === 1 && $stops[0]['qty'] === '0.09' && $stops[0]['price'] === '2940', 'engine: partial fill protected for its REAL size');
$t->expect(array_reduce($tps, fn($s, $o) => Dec::add($s, $o['qty']), '0') === '0.09', 'engine: take-profits re-split over the real size');
$t->expect(count(array_filter($venue->orders, fn($o) => $o['kind'] === 'trailing')) === 1, 'engine: native trailing placed');
$before = count($venue->calls);
$engine->surveil();
$t->expect(count($venue->calls) === $before, 'engine: surveillance is idempotent (second pass changes nothing)');
// Plan expiry with a partial fill: the unfilled entry goes, the position stays protected
$clock = $now + 301 * 60;
$engine->surveil();
$t->expect(!array_filter($venue->orders, fn($o) => $o['kind'] === 'entry') && isset($venue->positions['ETHUSDT']), 'engine: expiry cancels the unfilled entry, keeps the protected position');
// TP1 hit: size drops 0.09 -> 0.045 ; stop must move to breakeven, placed BEFORE the old one is cancelled
$first = $tps[0]['qty'];
$venue->positions['ETHUSDT']['size'] = Dec::sub('0.09', $first);
unset($venue->orders[$tps[0]['id']]);
$venue->calls = [];
$engine->surveil();
$placeIdx = array_search(true, array_map(fn($c) => str_starts_with($c, 'place stop'), $venue->calls), true);
$cancelIdx = array_search('cancel stop ETHUSDT', $venue->calls, true);
$newStop = array_values(array_filter($venue->orders, fn($o) => $o['kind'] === 'stop'))[0] ?? null;
$t->expect($newStop && $newStop['price'] === '3001.5' && $newStop['qty'] === $venue->positions['ETHUSDT']['size'], 'engine: breakeven stop (+0.05%) after TP1, full remaining size');
$t->expect($placeIdx !== false && $cancelIdx !== false && $placeIdx < $cancelIdx, 'engine: new stop placed before the old one is cancelled');
// Position gone (stopped at breakeven minus fees): leftovers cancelled, outcome recorded
$venue->balance = '999.2';
unset($venue->positions['ETHUSDT']);
$engine->surveil();
$t->expect(!$venue->openOrders('ETHUSDT') && $state->read()['plans']['p1']['status'] === 'closed', 'engine: closed position -> leftover orders cancelled, plan closed');
$g = $state->read();
$t->expect($g['plans']['p1']['pnl'] === '-0.8' && ($g['governor']['consecutive_losses'] ?? 0) === 1, 'engine: closed trade feeds the losing-streak breaker');
$t->expect(($g['governor']['realized_pnl'] ?? '') === '-0.8', 'engine: surveillance tracks the daily realized PnL');
// Orphan sweep
$venue->orders['99'] = ['id' => '99', 'symbol' => 'BTCUSDT', 'kind' => 'stop', 'side' => 'sell', 'price' => '1', 'qty' => '1', 'algo' => true];
$engine->surveil();
$t->expect(!isset($venue->orders['99']), 'engine: orphan protection cancelled');
// Kill switch
$venue->positions['BTCUSDT'] = ['symbol' => 'BTCUSDT', 'side' => 'short', 'size' => '0.01', 'entry_price' => '60000'];
$venue->calls = [];
$report = $engine->kill();
$t->expect(!$venue->positions && in_array('close BTCUSDT 0.01', $venue->calls, true) && !empty($state->read()['governor']['kill']), 'kill: positions closed at market and the switch persisted');
throws($t, fn() => $engine->execute(['id' => 'p3', 'created_at' => $clock] + $plan), RuleViolation::class, 'kill: no new entry after kill', 'Kill switch');
// Execute is all-or-nothing, plan ids are single-use, unmanaged positions are reported
$fv = new FakeVenue($market);
$fv->failEntryAt = 2;
$fs = new State($work, 'fail');
$fe = new Engine($expert, $fv, $fs, fn() => $now);
throws($t, fn() => $fe->execute($plan), \Trading\VenueError::class, 'engine: a failing second entry aborts execute');
$t->expect(!$fv->orders && ($fs->read()['plans']['p1']['status'] ?? '') === 'expired', 'engine: the first entry is withdrawn and the plan closed (all or nothing)');
throws($t, fn() => $fe->execute($plan), RuleViolation::class, 'engine: a plan id cannot be reused', 'already used');
$fv->positions['SOLUSDT'] = ['symbol' => 'SOLUSDT', 'side' => 'long', 'size' => '3', 'entry_price' => '150'];
$t->expect((bool)array_filter($fe->surveil(), fn($r) => str_contains($r, 'SOLUSDT: WARNING unmanaged')) && !$fv->orders, 'engine: a position without plan is reported, never touched');
// Arm (envelope must be physically separate)
$nv = new FakeVenue($hlMarket, false);
$nv->equity = '250';
$ne = new Engine($noob, $nv, new State($work, 'noob'), fn() => $now);
throws($t, fn() => $ne->arm(), RuleViolation::class, 'arm: refused when the account holds more than the envelope', 'dedicated sub-account');
$nv->equity = '100';
$t->expect($ne->arm()['armed'] === true, 'arm: accepted on a dedicated envelope account');
$ok = $ne->check(['id' => 'x', 'symbol' => 'ETH', 'side' => 'long', 'entries' => ['1380'], 'stop' => '1352', 'take_profits' => ['1414', '1440'], 'created_at' => $now]);
$t->expect($ok['basis'] === '100' && $ok['leverage'] === 2, 'arm: armed envelope accepts a valid plan');
// Round trip on a fake testnet venue that fills instantly
$rv = new FakeVenue(['min_notional' => '10'] + $hlMarket, false);
$rcfg = array_replace_recursive($noob, ['venue' => ['network' => 'testnet']]);
$rstate = new State($work, 'rt');
Engine::$sleep = function () use ($rv) {
	foreach ($rv->orders as $id => $o)
		if ($o['kind'] === 'entry') {
			$rv->positions[$o['symbol']] = ['symbol' => $o['symbol'], 'side' => 'long', 'size' => $o['qty'], 'entry_price' => $o['price']];
			unset($rv->orders[$id]);
		}
};
$log = (new Engine($rcfg, $rv, $rstate, fn() => $now))->roundtrip('ETH', 'testbuild');
$t->expect(($rstate->read()['roundtrip']['build'] ?? '') === 'testbuild' && !$rv->positions && !$rv->orders, 'roundtrip: fill, protect, cancel, close, flat, recorded per build');
throws($t, fn() => (new Engine(array_replace_recursive($noob, ['venue' => ['network' => 'mainnet']]), $rv, $rstate, fn() => $now))->roundtrip('ETH', 'b'), RuleViolation::class, 'roundtrip: refused on mainnet', 'testnet only');
Engine::$sleep = null;

// ---- binance wire (recording transport) --------------------------------------
$sent = [];
Http::$transport = function ($method, $url, $headers, $body) use (&$sent) {
	$sent[] = compact('method', 'url', 'headers', 'body');
	if (str_contains($url, '/fapi/v1/time'))
		return ['status' => 200, 'headers' => [], 'body' => '{"serverTime":'.(int)(microtime(true) * 1000).'}'];
	return ['status' => 200, 'headers' => [], 'body' => '{"algoId":1}'];
};
$secret = 'testsecret';
$bn = new Binance('testnet', new Http(), ['api_key' => 'K', 'api_secret' => $secret]);
$bn->placeStop('ETHUSDT', 'long', '2940', '0.09', 'tpabc-s');
$last = end($sent);
parse_str($last['body'], $p);
[$unsigned, $sig] = explode('&signature=', $last['body']);
$t->expect($last['method'] === 'POST' && str_ends_with($last['url'], '/fapi/v1/algoOrder'), 'binance: stop goes to POST /fapi/v1/algoOrder');
$t->expect($p['algoType'] === 'CONDITIONAL' && $p['type'] === 'STOP_MARKET' && $p['side'] === 'SELL' && $p['reduceOnly'] === 'true' && $p['workingType'] === 'MARK_PRICE', 'binance: CONDITIONAL, reduce-only, mark-price stop');
$t->expect($p['triggerPrice'] === '2940' && $p['quantity'] === '0.09' && !isset($p['stopPrice']) && !isset($p['closePosition']), 'binance: triggerPrice + explicit quantity, never stopPrice/closePosition');
$t->expect(hash_equals(hash_hmac('sha256', $unsigned, $secret), $sig), 'binance: signature covers exactly the string sent');
$t->expect(in_array('X-MBX-APIKEY: K', $last['headers'], true), 'binance: API key in header');
$t->expect(str_starts_with($last['url'], 'https://demo-fapi.binance.com/'), 'binance: testnet host');
$algo = new \ReflectionMethod(Binance::class, 'algo');
throws($t, fn() => $algo->invoke($bn, ['symbol' => 'ETHUSDT', 'side' => 'SELL', 'type' => 'STOP_MARKET', 'stopPrice' => '1', 'quantity' => '1', 'clientAlgoId' => 'x']), RuleViolation::class, 'binance: stopPrice structurally forbidden', 'stopPrice');
throws($t, fn() => $algo->invoke($bn, ['symbol' => 'ETHUSDT', 'side' => 'SELL', 'type' => 'STOP_MARKET', 'triggerPrice' => '1', 'closePosition' => 'true', 'clientAlgoId' => 'x']), RuleViolation::class, 'binance: closePosition structurally forbidden', 'closePosition');
throws($t, fn() => $algo->invoke($bn, ['symbol' => 'ETHUSDT', 'side' => 'SELL', 'type' => 'STOP_MARKET', 'triggerPrice' => '1', 'clientAlgoId' => 'x']), RuleViolation::class, 'binance: algo order without quantity refused', 'quantity');
$n = count($sent);
Http::$transport = fn() => ['status' => 418, 'headers' => [], 'body' => '{}'];
throws($t, fn() => (new Http())->send('GET', 'https://x'), \Trading\VenueError::class, 'http: 418 triggers the global backoff');
throws($t, fn() => (new Http())->send('GET', 'https://x'), \Trading\VenueError::class, 'http: backoff blocks further calls', 'backoff active');
Http::$backoffUntil = 0;
// The real curl path, offline: nothing listens on port 1 of the loopback
Http::$transport = null;
throws($t, fn() => (new Http(null, 2))->send('GET', 'https://127.0.0.1:1/'), \Trading\VenueError::class, 'http: native curl reports a network failure as a venue error', 'Network error');
throws($t, fn() => (new Http(null, 2))->send('GET', 'http://127.0.0.1:1/'), \Trading\VenueError::class, 'http: plain http refused (HTTPS only)', 'Protocol "http"');

// ---- hyperliquid wire --------------------------------------------------------
$t->expect(Hyperliquid::tick('1386.5', 4) === '0.1' && Hyperliquid::tick('65000', 5) === '1' && Hyperliquid::tick('0.5', 0) === '0.00001' && Hyperliquid::tick('0.5', 2) === '0.0001', 'hyperliquid: tick = 5 significant figures capped by 6 - szDecimals');
$sent = [];
Http::$transport = function ($method, $url, $headers, $body) use (&$sent) {
	$sent[] = compact('url', 'body');
	$req = json_decode($body, true);
	if (str_ends_with($url, '/info') && $req['type'] === 'meta')
		return ['status' => 200, 'headers' => [], 'body' => '{"universe":[{"name":"BTC","szDecimals":5,"maxLeverage":40},{"name":"ETH","szDecimals":4,"maxLeverage":25}]}'];
	return ['status' => 200, 'headers' => [], 'body' => '{"status":"ok","response":{"type":"order","data":{"statuses":[{"resting":{"oid":7}}]}}}'];
};
$hlKey = '0x0123456789012345678901234567890123456789012345678901234567890123';
$hl = new Hyperliquid('testnet', new Http(), '0x'.str_repeat('a', 40), $hlKey);
$hl->placeStop('ETH', 'long', '1352', '0.0359', 'cid');
$req = json_decode(end($sent)['body'], true);
$wire = $req['action']['orders'][0];
$t->expect(str_ends_with(end($sent)['url'], 'api.hyperliquid-testnet.xyz/exchange'), 'hyperliquid: testnet exchange endpoint');
$t->expect(array_keys($wire) === ['a', 'b', 'p', 's', 'r', 't', 'c'] && $wire['a'] === 1 && $wire['b'] === false && $wire['r'] === true, 'hyperliquid: stop wire keys in SDK order, asset index, sell, reduce-only');
$t->expect($wire['t'] === ['trigger' => ['isMarket' => true, 'triggerPx' => '1352', 'tpsl' => 'sl']], 'hyperliquid: market trigger, tpsl=sl');
$expect = HlSigner::signL1($req['action'], HlSigner::keyBytes($hlKey), $req['nonce'], false);
$t->expect($req['signature'] === $expect, 'hyperliquid: request signed for testnet (source b) with the agent key');
throws($t, fn() => $hl->placeTrailing('ETH', 'long', '1', '1', 'c'), TradingError::class, 'hyperliquid: no native trailing');
Http::$transport = null;

// ---- journal and cache -------------------------------------------------------
$old = umask(0077);
$jdir = "$work/journal";
$jv = new FakeVenue($market);
$jv->failEntryAt = 1;
$journaled = new JournaledVenue($jv, new Journal($jdir, ['venue' => 'fake', 'network' => 'testnet']));
$journaled->placeStop('ETHUSDT', 'long', '2940', '0.09', 'tpx-s');
throws($t, fn() => $journaled->placeEntry('ETHUSDT', 'buy', '3000', '0.09', 'tpx-e1'), \Trading\VenueError::class, 'journal: the venue exception still reaches the caller');
$journaled->account();
$lines = file("$jdir/journal.log", FILE_IGNORE_NEW_LINES) ?: [];
$events = array_map(fn($l) => json_decode(substr($l, strpos($l, ' ') + 1), true), $lines);
$t->expect(count($lines) === 2 && preg_match('/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ \{/', $lines[0]), 'journal: one timestamped JSON line per mutation, reads not journaled');
$t->expect($events[0]['event'] === 'place_stop' && $events[0]['ok'] === true && $events[0]['args']['trigger'] === '2940' && $events[0]['venue'] === 'fake', 'journal: successful mutation recorded with its arguments and context');
$t->expect($events[1]['event'] === 'place_entry' && $events[1]['ok'] === false && $events[1]['error'] === 'injected failure', 'journal: failed mutation recorded with the error');
$t->expect((fileperms("$jdir/journal.log") & 0777) === 0600, 'journal: file private under the plugin umask');
$cache = new Cache("$work/cache");
$fetches = 0;
$fetch = function () use (&$fetches) { $fetches++; return ['symbols' => ['ETHUSDT']]; };
$a = Http::cached($cache, 'unit.rules', 60, $fetch);
$b = Http::cached($cache, 'unit.rules', 60, $fetch);
$t->expect($a === $b && $fetches === 1, 'cache: public rules fetched once within the TTL');
Http::cached(null, 'unit.rules', 60, $fetch);
$t->expect($fetches === 2, 'cache: no cache = direct call');
throws($t, fn() => Http::cached($cache, 'unit.fail', 60, fn() => throw new \Trading\VenueError('down')), \Trading\VenueError::class, 'cache: a failed fetch is not cached');
$t->expect(!$cache->get('unit.fail'), 'cache: nothing stored after a failure');
$cache->set('unit.old', ['x' => 1], -1);
$t->expect(!$cache->get('unit.old'), 'cache: an expired entry is a miss');
file_put_contents("$work/cache/".hash('sha256', 'unit.bad').'.json', '{broken');
$t->expect(!$cache->get('unit.bad'), 'cache: an unreadable entry is a miss, never an error');
$t->expect((fileperms("$work/cache/".hash('sha256', 'unit.rules').'.json') & 0777) === 0600, 'cache: entries private under the plugin umask');
symlink("$work/cache", "$work/cache-link");
throws($t, fn() => new Cache("$work/cache-link"), TradingError::class, 'cache: symlinked directory refused', 'symlinked');
umask($old);

// ---- state -------------------------------------------------------------------
$s = new State($work, 'perm');
$s->update(fn($x) => ['a' => 1]);
$t->expect((fileperms($s->path()) & 0777) === 0600, 'state: file is private (0600)');
file_put_contents($s->path(), '{broken');
throws($t, fn() => $s->read(), TradingError::class, 'state: corrupt file refused, never treated as empty', 'Corrupt');
throws($t, fn() => new State($work, '../x'), TradingError::class, 'state: name cannot escape the directory');

exit($t->report());
