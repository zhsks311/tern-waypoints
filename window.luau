--!strict
-- 지금 보는 omp 대화에서 내 말을 모아 점 줄로, 화면 위로 지나간 마지막 말은 상단 상자로 보여 준다(ui.luau). 누르면 그 위치로 스크롤한다.
-- 플러그인 함수에는 칸의 화면 위치와 스크롤이 없다. 위치를 재고 스크롤을 옮기는 일만 Tern의 창 명령(tern ctl)으로 하고,
-- 크기나 스크롤이 바뀐 것은 화면 조각의 감지 요소(ui.luau의 watch)가 알려 준다.

local t = tern.i18n.t

type Prompt = { text: string, day: string, time: string }
type Box = { left: number, top: number, right: number, bottom: number, below: number, railTop: number, railHeight: number }
type Seat = { box: Box, height: number, count: number, last: string, tops: { number }, marks: { number }, now: number, total: number }

local POLL_MS = 1000
local TEXT_CHARS = 300 -- 상단 상자를 채우고 남는 길이. 붙여 넣은 긴 글을 통째로 다듬으면 창이 멈칫한다.
local TEXTS_AT_ONCE = 20 -- 한 번에 글을 읽을 말의 수(약 4ms)
local MAX_JUMP_STEPS = 5
local CTL_TIMEOUT_MS = 5000
local SETTLE_MS = 200 -- 창 크기를 바꾸거나 스크롤하는 동안에는 재지 않고, 멈춘 뒤에 한 번 잰다
local SHOWN_PANE = ".tn-pane.on:not(.off, .leaving)" -- 닫은 칸도 0.4초쯤 .on인 채로 남는다
local SHOWN_VIEW = `{SHOWN_PANE} > .tn-body > .tv, {SHOWN_PANE} .tv-bar` -- 대화 칸과 스크롤바
local SHOWN_CHAT = SHOWN_PANE .. " .tv-block:not(.gone)" -- omp가 셸로 돌아가지 않고 다시 켜지면 예전 화면이 말풍선째 숨은 채 남는다
local AREA = ".plugin-mount[data-plugin='waypoints'] .area"
local PIN = ".plugin-mount[data-plugin='waypoints'] .pin"
local FROZEN_PIN = ".plugin-mount[data-plugin='waypoints'] .frozen .pin"
local PROBE = ".plugin-mount[data-plugin='waypoints'] .probe:not(.back) div"
local RULER = ".plugin-mount[data-plugin='waypoints'] .grow div"
local RULER_PX = 20000 -- ui.css의 .grow div 높이. 그려진 높이와 견줘 Tern의 화면 확대 비율을 안다.
local SLOT_PX = 24 -- 점 하나가 차지하는 높이(ui.css의 .slot)
local BACK_BUTTON_PX = 27 -- 점 줄 아래에 비우는 높이(ui.css의 .dots)
local GROUP_SIZE = 5
local MIN_ROOM = 6 -- group_sizes가 답을 낼 수 있는 가장 적은 자리
local SPOT_PX = 20 -- 스크롤바 위치에 맞춘 배치에서 점 하나가 차지하는 높이(ui.css의 .spread .slot). 이보다 가까우면 묶는다.
local PIN_LINE_PX = 52 -- 상단 상자에 든 글 한 줄의 높이(ui.css의 .pin)
-- 아래 세 선은 대화 칸의 맨 위에서 말풍선까지의 거리다. 상단 상자는 20~72px에 있다.
local ABOVE_LINE_PX = 50 -- 말풍선의 첫 줄이 상단 상자에 반쯤 가린다. 여기를 지나간 마지막 말을 상자에 보인다.
local LANDING_LINE_PX = 89 -- 눌러서 이동한 말이 멈추는 자리. 상단 상자 바로 아래다.
local READING_LINE_PX = 114 -- 여기까지 올라온 마지막 말의 점에 색을 켠다.
local MARK_GAP_PX = 31 -- 스크롤바의 표시가 가리키는 곳에서 말풍선까지
local NEAR_TOP_PX = 100 -- 이보다 위에서는 스크롤 신호의 거리와 비율(정수)로 전체 길이를 구하면 크게 틀린다
local LOCATE_MS = 2000 -- 올라가서 읽는 동안 아래에서 답이 길어질 때 구간을 다시 잡는 간격
local CALM_MS = 500 -- 스크롤이 멈추고 이만큼 지나면 화면 조각을 보통 상태로 되돌린다

local shownPane: number? = nil
local tiling = "" -- 보는 탭의 칸 배치
local prompts: { string } = {} -- 대화에 그려진 순서대로 내 말의 번호
local texts: { [string]: Prompt? } = {}
local unread = 0 -- 글을 아직 읽지 않은 말의 수. 최근 말부터 읽어서 오래된 말이 남는다.
local reading: TimerHandle? = nil -- 예약한 read_texts
local seenSize = -1 -- 목록을 마지막으로 읽었을 때 대화의 항목 수
local nextListAt = 0
local box: Box? = nil
local edge: { left: number, top: number, right: number, bottom: number }? = nil -- 탭의 끝에 닿은 대화 칸이 창의 그쪽 끝에서 떨어진 거리
local zoom = 1 -- Tern이 화면 조각을 확대하는 비율(글자 크기에 따라 다르다). 한 번 그린 뒤에야 잴 수 있어, 잰 값을 다음에도 쓴다.
local paneHeight = 0 -- 점 줄이 들어갈 높이. 창 크기를 바꾸는 동안에는 화면 조각이 먼저 알려 준다.
local layout = "" -- 점마다 맡은 말. 바뀌면 읽는 위치의 구간을 다시 잡는다.
local groups: { number } = {}
local followBar = tern.kv.get("layout") == "scrollbar" -- 점을 스크롤바의 표시와 같은 높이에 놓는다. 아니면 같은 간격으로 놓는다.
local evenly = not followBar -- 지금 같은 간격으로 그린다. 스크롤바가 없는 짧은 대화는 followBar여도 그렇다.
local marks: { number } = {} -- 말마다, 대화 칸의 맨 위에서 스크롤바의 표시까지의 거리
local peeking = false -- 점에 마우스를 올려 두었다
local held = false -- 그동안 점을 옮기지 않고 미뤘다
local offset, share = 0, 1 -- 대화를 맨 위에서 스크롤한 거리와 비율
local scrollable = 0 -- 끝까지 스크롤하는 거리
local tops: { number } = {} -- 말마다, 말풍선이 대화 칸의 맨 위에 닿을 때까지 스크롤하는 거리
local topsChanged = false -- place를 다시 해야 한다
local placed = 0 -- place를 했을 때 스크롤한 거리
local busy = false -- 답이 쓰이는 중이다. 1초마다 확인한다.
local stale = true -- 대화 길이나 점이 바뀌어 tops를 처음부터 다시 구해야 한다
local away = false -- tops를 구한 뒤 맨 아래가 아닌 곳에 있었다
local nextLocateAt = 0
local locating: TimerHandle? = nil -- 예약한 locate
local reels = 0 -- 상단 상자의 keyframes를 만든 횟수
local sentText = "" -- 상단 상자에 마지막으로 보낸 글
local sheets: { [string]: string } = {}
local mounted = false
local chats = 0 -- 지금까지 그린 대화의 수. 바뀌면 화면 조각이 점을 모두 새로 만든다(ui.luau의 draw_dots).
local seats: { [number]: Seat } = {} -- 칸마다 마지막으로 구한 자리와 말의 위치. 그 칸으로 돌아오면 다시 맞출 때까지 이것으로 그린다.
local measuring = false
local measureAgain = false
local resizing: TimerHandle? = nil -- 창 크기가 멈추기를 기다린다
local jumping = false
local calming: TimerHandle? = nil -- 예약한 calm의 끝
local carried = 0 -- 대화에 전달할 휠
local carrying = false

-- 창 명령은 데몬 소켓 이름만 있으면 받는다. 플러그인이 띄운 프로세스에는 이 값이 비어 있어 직접 넣는다.
local socket = tern.getenv("TERN_DAEMON_SOCKET")
	or if tern.runtime.os == "windows"
		then `\\\\.\\pipe\\tern-{tern.getenv("USERNAME")}`
		else string.gsub(tern.plugin.data, "/[^/]+/[^/]+$", "/daemon.sock") -- 설정 폴더. 소켓 경로는 104자를 넘을 수 없어 `..`를 쓰지 않는다

local function ctl(words: { string }, done: (reply: any?, cx: WindowCx) -> ())
	local argv = { "tern", "ctl" }
	table.move(words, 1, #words, 3, argv)
	local opts = { cwd = tern.plugin.data, env = { TERN_PANE_SOCKET = socket }, timeout_ms = CTL_TIMEOUT_MS }
	tern.process.run(argv, opts, function(result: any, maybeCx: WindowCx?)
		local ok, reply = pcall(tern.json.decode, result.stdout)
		done(if ok and reply and reply.ok then reply else nil, assert(maybeCx))
	end)
end

--- 화면을 `px`만큼 내린다. 휠은 포인터 아래에 있는 것을 움직이므로, 대화 칸의 스크롤바에서 굴린 것으로 해 포인터가 어디 있든 대화가 움직이게 한다.
--- 스크롤바는 굴리는 순간 Tern이 찾는다. 재어 둔 자리에서 굴리면, 그사이 칸이 움직였을 때 옆 칸이나 파일 목록이 움직인다.
--- 굴린 뒤에는 글이 없는 왼쪽 여백으로 옮겨, 스크롤바에 마우스를 올린 표시가 남지 않게 한다. 실제 포인터는 그대로다.
--- 명령 사이에 포인터가 움직일 틈을 줄이려고 파일로 묶어 보낸다. 창 명령 scroll은 0.5초 뒤에야 움직여 쓰지 않는다.
local function wheel(area: Box, px: number, done: () -> ())
	local script = tern.plugin.data .. "/scroll.txt"
	local steps = {
		`hover "{SHOWN_PANE}.agent .tv-bar"`,
		`wheel 0 {math.round(px)}`,
		`move {area.left + 4} {area.railTop + area.railHeight / 2}`,
	}
	tern.fs.write(script, table.concat(steps, "\n") .. "\n")
	ctl({ "--file", script }, done)
end

--- 스타일을 바꾸면 Tern이 창 전체를 다시 계산한다(약 18ms). 달라졌을 때만 바꾼다.
local function restyle(name: string, source: string)
	if sheets[name] ~= source then
		sheets[name] = source
		tern.css(name, source)
	end
end

local function gather(node: any, kind: string, role: string?, found: { any })
	local props = node.p
	if node.k == kind and (role == nil or (props and props.role == role)) then
		table.insert(found, node)
	end
	for _, child in node.c or {} do
		gather(child, kind, role, found)
	end
end

local function day_name(month: string, day: string): string
	return t("day", { month = tostring(tonumber(month)), day = tostring(tonumber(day)) })
end

--- omp는 보낸 시각을 omp가 켜진 환경의 나라별 표기로 적는다. `2026/12/17 오후 10:10:58`, `12/17/2026, 10:10:58 PM`,
--- `17.12.2026, 22:10:58`처럼 순서도 다르다. 날짜와 시각으로 나눠 창의 언어로 다시 쓰고, 모르는 모양이면 그대로 보여 준다.
local function split_stamp(stamp: string): (string, string)
	local time = string.match(stamp, "(%d+:%d+):%d+")
	local first, second, third = string.match(string.gsub(stamp, "%d+:%d+:%d+", ""), "(%d+)%D+(%d+)%D+(%d+)")
	if not (time and first) then
		return "", stamp
	end
	local month, day = second, if #first == 4 then third else first
	-- 월을 먼저 쓰는 나라는 오전과 오후를 대문자 AM, PM으로 적는다
	if #first < 4 and tonumber(first) <= 12 and (tonumber(second) > 12 or string.find(stamp, "[AP]M")) then
		month, day = first, second
	end
	local half = string.match(string.lower(stamp), "([ap])%.?m")
	if half == "a" or string.find(stamp, "오전") or string.find(stamp, "上午") then
		time = t("am", { time = time })
	elseif half == "p" or string.find(stamp, "오후") or string.find(stamp, "下午") then
		time = t("pm", { time = time })
	else
		time ..= string.match(stamp, "%d+:%d+:%d+(%s*[^%d%s%p]%S*)") or "" -- 다른 나라 말로 적힌 오전, 오후는 그대로 둔다
	end
	return day_name(month, day), time
end

local function read_prompt(cx: WindowCx, pane: number, id: string): Prompt?
	local tree: any = cx.session:surface(pane, { root = id, depth = 4, nodes = 80 })
	if not (tree and tree.main) then
		return nil
	end
	local blocks: { any }, times: { any } = {}, {}
	gather(tree.main, "md", nil, blocks)
	gather(tree.main, "text", "omp.user.time", times)
	local words = {}
	for _, node in blocks do
		table.insert(words, (node.p and node.p.text) or "")
	end
	local text = table.concat(words, " ")
	local cut = utf8.offset(text, TEXT_CHARS + 1)
	text = if cut then string.sub(text, 1, cut - 1) else text
	for _, mark in { "\u{85}", "\u{2028}", "\u{2029}", "%s+" } do -- 줄을 나누는 글자가 남으면 상단 상자의 글이 한 줄씩 밀린다
		text = string.gsub(text, mark, " ")
	end
	text = string.gsub(text, "^ ", "")
	local day, time = split_stamp(if times[1] then times[1].p.title or "" else "")
	return { text = if text == "" then t("no_text") else text, day = day, time = time }
end

--- 대화에 든 항목 수. 목록을 다 읽지 않고(항목 800개에 약 10ms) 바뀌었는지만 싸게 안다. omp 대화가 아니면 nil.
local function chat_size(cx: WindowCx, pane: number): number?
	local info = cx.session:pane(pane)
	if not (info and info.kind == "agent") then
		return nil
	end
	local tree: any = cx.session:surface(pane, { depth = 1, nodes = 1 })
	if not (tree and tree.surface.role == "omp.session" and tree.main) then
		return nil
	end
	return tree.main.more or 0
end

local function list_prompts(cx: WindowCx, pane: number): { string }
	local tree: any = cx.session:surface(pane, { depth = 1, nodes = 5000 })
	local found = {}
	for _, node in tree.main.c or {} do
		if node.p and node.p.role == "omp.user" then
			table.insert(found, node.id)
		end
	end
	return found
end

--- 점 하나가 맡을 말의 수를 오래된 순서로 돌려준다. 자리가 모자랄 때만 오래된 말부터 5개씩 묶고,
--- 그래도 모자라면 오래된 묶음부터 둘씩 합친다. 나머지 최근 말은 하나씩 그린다.
local function group_sizes(count: number, room: number): { number }
	local sizes = {}
	local grouped = 0
	if count > room then
		local recent = math.clamp((room - 4) // 3, 1, 5) -- 늘 하나씩 남길 최근 말. 화면을 위아래로 나눠도(19칸) 5개다.
		local fives = math.min(math.ceil((count - room) / 4), (count - recent) // GROUP_SIZE)
		local places = room - recent - 4
		local merged = 1
		while math.ceil(fives / (2 * merged)) > places do
			merged *= 2
		end
		local blocks = math.ceil(fives / merged)
		local doubled = math.max(0, blocks - places)
		grouped = GROUP_SIZE * fives
		for index = 1, blocks - doubled do
			local take = math.min(fives, if index <= doubled then 2 * merged else merged)
			table.insert(sizes, GROUP_SIZE * take)
			fives -= take
		end
	end
	for _ = grouped + 1, count do
		table.insert(sizes, 1)
	end
	return sizes
end

--- 스크롤바의 표시 높이에 놓을 점마다, 맡을 말의 수와 높이를 돌려준다. 앞의 점에서 SPOT_PX 안에 있는 말은 그 점에 묶고, 묶은 점은 가운데에 놓는다.
local function group_near(heights: { number }): ({ number }, { number })
	local sizes, centers = {}, {}
	local first = 0
	for _, height in heights do
		if #sizes > 0 and height - centers[#centers] < SPOT_PX then
			sizes[#sizes] += 1
			centers[#centers] = (first + height) / 2
		else
			first = height
			table.insert(sizes, 1)
			table.insert(centers, height)
		end
	end
	return sizes, centers
end

--- 점을 스크롤바의 표시와 같은 높이로 옮긴다. 마우스를 올려 둔 동안에는 누르려던 점이 움직이지 않게 미룬다.
local function spread()
	if peeking then
		held = true
		return
	end
	local length = math.max(SPOT_PX, paneHeight / zoom - BACK_BUTTON_PX)
	local heights = {}
	for index, mark in marks do
		heights[index] = math.clamp(mark / zoom, SPOT_PX / 2, length - SPOT_PX / 2)
	end
	local sizes, centers = group_near(heights)
	local rules = {}
	local first = 1
	for index, center in centers do
		rules[index] =
			`.plugin-mount[data-plugin='waypoints'] .spread .slot[data-first='{first}'] \{ display: block; top: {100 * center / length}%; \}`
		first += sizes[index]
	end
	restyle("spots", table.concat(rules, "\n"))
	if evenly or table.concat(sizes, " ") ~= table.concat(groups, " ") then
		evenly, groups = false, sizes
		tern.ui.update("prompts", { prompts = prompts, groups = groups, evenly = evenly })
	end
end

--- 스크롤한 거리가 `at`일 때 `line`을 지나간 마지막 말. 없으면 0이다.
local function passed(at: number, line: number): number
	for index = #tops, 1, -1 do
		if tops[index] - line * zoom <= at then
			return index
		end
	end
	return 0
end

--- 점마다 색이 켜질 구간과, 상단 상자가 말마다 한 줄씩 올라갈 자리를 스타일로 준다. 스크롤하는 동안 바꾸는 일은 Tern이 한다(ui.css의 .dot::before, .reel).
--- `now`는 지금 스크롤한 거리(이동하기 직전에는 도착할 곳), `total`은 끝까지의 거리다.
---
--- 화면 밖의 답은 뒤늦게 높이가 정해지고, 답이 쓰이는 동안에는 아래가 길어진다. 그러면 보이는 것은 그대로인데 위나 아래에서 잰 거리가 바뀐다.
--- 그래서 양쪽에서 재어, 둘 다 now보다 올라갔을 때는 아래에서 잰 거리를, 둘 다 내려갔을 때는 위에서 잰 거리를 쓴다.
--- 올라갈 때는 위쪽이, 내려갈 때는 아래쪽이 새로 그려지기 때문이다. 한쪽만 바뀌었으면 화면은 그대로인 것이다.
--- 답이 쓰이는 동안에는 아래에서 잰 거리가 금방 낡으므로 위에서 잰 거리만 쓴다. 다른 칸을 보다 돌아와서(`back`) 그사이 답이 길어졌을 수 있을 때도 그렇다.
local function place(now: number, total: number, back: boolean?)
	if #tops == 0 or not topsChanged and math.abs(now - placed) < 1 then
		return
	end
	topsChanged, placed = false, now
	seats[shownPane :: number] = {
		box = box :: Box,
		height = paneHeight,
		count = #prompts,
		last = prompts[#prompts],
		tops = tops,
		marks = marks,
		now = now,
		total = total,
	}
	if followBar then
		spread()
	end
	local growing = busy or back == true
	local function px(length: number): number -- 여기서 준 길이는 Tern이 다시 확대한다
		return math.round(length / zoom)
	end
	-- 2px 넘게 움직여야 스크롤한 것으로 본다. 맨 아래에 머무는 동안은 답을 따라 내려가는 것으로 친다.
	local at, length = px(now), px(total)
	local up, down = at - 2, math.min(at + 2, length - 2)
	local function edge(top: number): string
		return if growing
			then `{top}px`
			elseif top <= at then `min({up}px, calc(100% - {length - top}px))`
			else `max({top}px, calc(100% - {length - down}px))`
	end

	local rules = {}
	local first, from = 1, "0px" -- 첫 말보다 위(omp 로고)를 볼 때도 첫 점을 켠다
	for index, size in groups do
		local after = first + size
		local to = "10000000px"
		if tops[after] then
			-- 끝의 짧은 말들은 더 스크롤할 수 없어 읽는 선까지 올라오지 못한다. 맨 아래에 닿기 전 24px마다 하나씩 켠다.
			to = edge(math.max(0, math.min(px(tops[after]) - READING_LINE_PX, length - 2 - 24 * (#tops - after))))
		end
		-- 마지막 말은 다른 말을 읽는 구간에서 색을 끈다
		local range = if first == #tops then `0px {from}` else `{from} {to}`
		rules[index] =
			`.plugin-mount[data-plugin='waypoints'] .slot[data-first='{first}'] .dot::before \{ animation-range: {range}; \}`
		first, from = after, to
	end

	-- 지나간 말의 수에 1을 더해, 위에서 잰 것은 상자의 글자 크기로, 아래에서 잰 것은 띠의 높이로 적는다. 띠의 transform에서 100em과 100%로 읽는다.
	-- 스크롤이 now에서 위나 아래로 벗어난 것은 0.5를 빼거나 더해 알린다.
	local passes = { [0] = 0 }
	local here = 0
	for index, top in tops do
		passes[index] = math.max(1, px(top) - ABOVE_LINE_PX)
		here = if passes[index] <= at then index else here
	end
	local byTop, byRest = {}, {}
	local far, low = math.max(passes[#tops], at), math.max(1, length - 2)
	local function step(steps: { string }, top: number, whole: number, value: string)
		if top <= whole then
			table.insert(steps, string.format("%.4f%% { %s; }", 100 * top / whole, value))
		end
	end
	for index = 0, #tops do
		local top = passes[index]
		step(byTop, top, far, `font-size: {if index == here and not growing then index + 0.5 else index + 1}px`)
		step(byRest, top, low, `height: {100 * index + 100}px`)
		if index == here then
			step(byTop, math.max(top, up), far, `font-size: {index + 1}px`)
			step(byRest, math.min(at + 2, passes[index + 1] or low), low, `height: {100 * index + 150}px`)
		end
	end
	restyle("dots", table.concat(rules, "\n"))
	-- 두 수가 모두 here보다 작으면 100%, 모두 크면 100em, 아니면 here를 쓴다
	local line = `{100 * here + 100}px`
	local lines = if growing
		then "100em"
		else `max(min(100%, {line}), {line} - 10000 * max(0px, {line} - 100em - 25px)) + min(max(100em, {line}), {line} + 10000 * max(0px, 100% - {line} - 25px)) - {line}`
	reels += 1 -- 같은 이름의 keyframes는 고쳐 보내도 Tern이 처음 것을 계속 쓴다
	restyle("pin", table.concat({
		`@keyframes waypoints-top-{reels} \{ {table.concat(byTop, " ")} 100% \{ font-size: {#tops + 1}px; \} \}`,
		`@keyframes waypoints-rest-{reels} \{ {table.concat(byRest, " ")} 100% \{ height: {100 * #tops + 100}px; \} \}`,
		`{PIN} \{ animation-name: waypoints-pin, waypoints-top-{reels}; animation-range: {edge(passes[1])} 10000000px, 0px {far}px; \}`,
		`{PIN} .reel \{ animation-name: waypoints-rest-{reels}; animation-range: calc(100% - {length}px) calc(100% - 2px); `
			.. `transform: translateY(calc(-{PIN_LINE_PX / 100} * ({lines} - 200px))); \}`,
		-- 눌러서 이동하는 동안과 도착해서 둘레의 답이 그려지는 동안에는 도착할 곳의 말로 고정한다
		`{FROZEN_PIN} \{ animation-name: none; transform: {if here > 0 then "none" else "translateY(-10000px)"}; \}`,
		`{FROZEN_PIN} .reel \{ animation-name: none; transform: translateY({(1 - here) * PIN_LINE_PX}px); \}`,
	}, "\n"))
end

--- 창 명령 state의 답에 든 Tern 스크롤바의 표시로 tops를 어림한다. 대화 전체에서 말마다의 위치는 여기에만 있다.
--- 표시는 막대의 1px 단위로 뭉뚱그려져 있어, 긴 대화에서는 100px 넘게 어긋난다.
--- 원격 기기의 칸은 답에 적힌 번호가 shownPane과 달라서 번호를 견주지 않는다. 묻는 사이에 칸이 바뀌었는지는 부르는 쪽이 확인한다.
local function estimate(state: any): boolean
	local rail = state and state.focused and state.focused.rail
	if not (rail and rail.thumb and rail.marks and box) then
		return false
	end
	local view = box.railHeight + 4 -- 막대의 높이가 곧 대화가 보이는 높이다
	-- 맨 위 근처에서는 나눌 값이 너무 작아 손잡이 길이로 구한다. 손잡이는 28px보다 짧아지지 않아서 긴 대화에서는 전에 구한 값이 더 맞다.
	scrollable = if offset > NEAR_TOP_PX
		then offset / share
		else math.max(scrollable, view * (box.railHeight / rail.thumb[2] - 1))
	local missing = math.max(0, #prompts - #rail.marks) -- 오래된 말의 표시는 빠질 수 있다. 방금 보낸 말은 표시가 먼저 생기므로, 표시가 더 많으면 앞에서부터 센다.
	for index = 1, #prompts do
		local mark = rail.marks[index - missing]
		marks[index] = if mark then mark - box.top else 0
		tops[index] = if mark
			then (mark + 0.5 - box.railTop) / box.railHeight * (scrollable + view) + MARK_GAP_PX * zoom
			else 0
	end
	topsChanged, stale = true, false
	return true
end

--- 감지 요소의 크기에 든, 대화를 스크롤한 거리와 비율(ui.css의 .probe). 1px씩 더해져 있다.
local function probed(rect: { number }): (number, number)
	return rect[3] - zoom, 1 - (rect[4] / zoom - 1) / 1000000
end

local measure: () -> ()

--- 화면 가까이에 그려져 있는 말은 실제 위치로 tops를 바로잡고, 구간을 다시 잡는다. 창 명령 dump의 답에는 말의 번호가 없으므로,
--- `index`번째 말의 안쪽 요소도 함께 찾아 몇 번째 말인지 안다. `done`에는 스크롤한 거리, 끝까지의 거리, 그려져 있는 첫 말과 끝 말을 준다.
--- 대화 칸의 자리도 함께 읽어, 재어 둔 자리와 다르면 같아질 때까지 다시 잰다.
local function look(index: number, done: ((now: number?, total: number, first: number, last: number) -> ())?)
	local pane, id = shownPane, prompts[index]
	local selector = `{SHOWN_VIEW}, {SHOWN_CHAT} [data-role='omp.user'], {SHOWN_CHAT} [data-id='{id}'] > .sf-card-body, {PROBE}`
	ctl({ "dump", selector }, function(reply, _cx)
		local now: number?, total = nil, scrollable
		local first, last = 1, 0
		local drawn: { number } = {}
		local nth: number? = nil -- drawn에서 index번째 말의 자리
		local view, rail
		for _, element in if reply then reply.elements else {} do
			if string.find(element.path, "probe", 1, true) then
				local at, part = probed(element.rect)
				now, total = at, if at > 5 then at / part else total -- 맨 위에서는 둘 다 0이라 나눌 수 없다
			elseif string.find(element.path, "sf-card-body", 1, true) then
				nth = #drawn
			elseif string.find(element.path, "tv%-bar[^>]*$") then
				rail = element.rect
			elseif string.find(element.path, "tn%-body[^>]*>[^>]*$") then
				view = element.rect
			else
				table.insert(drawn, element.rect[2])
			end
		end
		if box and view and rail and (view[1] ~= box.left or view[2] ~= box.top or rail[4] - 4 ~= box.railHeight) then
			stale = true -- 칸이 방금 움직였거나, 탭을 옮기는 도중에 이전 칸을 쟀다
			measure()
		end
		if not (now and box and view and pane == shownPane and prompts[index] == id) then
			now = nil
		elseif nth then
			first, last = index - nth + 1, index - nth + #drawn
			for order, y in drawn do
				local at, top = first + order - 1, now + y - view[2]
				if tops[at] and math.abs(tops[at] - top) > 2 then
					tops[at], topsChanged = top, true
				end
			end
			-- 어림한 위치가 실제 위치와 앞뒤가 바뀌지 않게 한다
			for at = math.min(first, #tops) - 1, 1, -1 do
				tops[at] = math.min(tops[at], tops[at + 1])
			end
			for at = last + 1, #tops do
				tops[at] = math.max(tops[at], tops[at - 1])
			end
		end
		if now and (done or not jumping) then -- 이동하는 동안에는 도착할 곳에 맞춰 두었다. 그 전에 locate가 물어본 답으로 되돌리지 않는다.
			place(now, total)
		end
		if done then
			done(now, total, first, last)
		end
	end)
end

--- 화면 가운데에서 가장 가까운 말. 그려져 있는 말이 하나라도 있으면 이 말도 그려져 있다.
local function nearest(): number
	if share >= 0.9999 then
		return #prompts
	end
	local middle = offset + paneHeight / 2
	local best = #tops
	for index = #tops - 1, 1, -1 do
		if math.abs(tops[index] - middle) < math.abs(tops[best] - middle) then
			best = index
		end
	end
	return best
end

local show: () -> ()

--- tops를 맞추고 구간을 다시 잡는다.
local function locate_now()
	nextLocateAt = tern.now() + LOCATE_MS
	away = false
	if not stale then
		return look(nearest())
	end
	local pane = shownPane
	ctl({ "state" }, function(state, _cx)
		if pane ~= shownPane then
			return
		elseif estimate(state) then
			look(nearest())
		else -- 아직 스크롤할 것이 없다. 대화가 길어져 스크롤이 생기면 곧바로 다시 구한다.
			nextLocateAt = 0
			if not evenly then
				evenly, tops = true, {}
				show()
			end
		end
	end)
end

--- 스크롤이 멈춘 뒤에 locate_now를 부른다. 처음 보는 구간을 아주 빠르게 굴리는 동안에는 상자가 몇 개 앞서갈 수 있다.
--- 도중에도 맞춰 보았지만 화면이 끊기는 데 비해 나아지지 않았다.
local function locate()
	if locating then
		return
	end
	locating = tern.timer(math.max(SETTLE_MS, nextLocateAt - tern.now()), function()
		locating = nil
		if not (jumping or resizing or measuring) then -- 이 일들은 끝나면 다시 부른다
			locate_now()
		end
	end)
end

--- 미뤄 둔 locate를 없앤다. 다음에 부르면 기다리지 않고 곧바로 맞춘다.
local function hurry()
	nextLocateAt = 0
	if locating then
		locating:cancel()
		locating = nil
	end
end

--- 화면 조각의 상태를 바꾼다(ui.css의 .frozen, .jumping).
local function set_mode(mode: string)
	if mounted then
		tern.ui.update("prompts", { mode = mode })
	end
end

--- 스크롤이 멈추기를 기다렸다가 화면 조각을 보통 상태로 되돌린다.
local function calm()
	if calming then
		calming:cancel()
	end
	calming = tern.timer(CALM_MS, function()
		calming = nil
		if not jumping then
			set_mode("")
		end
	end)
end

--- 화면 조각이 받은 휠을 대화에 전달한다. 점이나 상자 위에서 굴린 휠은 대화로 가지 않고, 이동하는 동안 굴린 휠은 이동과 부딪히므로 끝난 뒤에 전달한다.
--- Tern은 포인터가 움직일 때까지 뒤이은 휠도 처음 닿은 요소로 보내는데, 대신 굴리면서 포인터를 옮기면 그다음 휠부터는 대화로 바로 간다.
local function carry(px: number)
	carried = if box then carried + px else 0
	if carrying or jumping or not box or carried == 0 then
		return
	end
	carrying = true
	wheel(box, carried, function()
		carrying = false
		carry(0)
	end)
	carried = 0
end

--- 화면 조각이 스크롤 신호로 보낸 값(ui.luau의 watch). 너비는 스크롤한 거리, 높이는 아래에 남은 비율이고 1px씩 더해져 있다.
local function scrolled(value: string)
	if calming then
		calm()
	end
	local size, rest = string.match(value, "^(%S+) (%S+)$")
	local was = offset
	offset = (tonumber(size) or 1) - 1
	share = 1 - ((tonumber(rest) or 1) / zoom - 1) / 1000000
	-- 한 줄 넘게 어긋났다. 맨 위에서는 늘 0이라 알 수 없으므로 기억해 둔다.
	-- 스크롤바에 맞춘 점은 맨 위 근처에서 몇 px만 어긋나도 수십 px 벗어나 있다.
	if math.abs(offset - share * scrollable) > (if followBar then 2 else 16) then
		stale = true
	end
	if share >= 0.9999 then
		return -- 맨 아래에서는 답이 길어지는 동안 계속 움직인다. 그때마다 취소하면 끝내 실행되지 않는다.
	end
	away = true
	if math.abs(offset - was) > 1 then -- 사용자가 스크롤한다. 멈추면 settled가 곧바로 맞추게 한다.
		hurry()
	end
end

--- 스크롤이 멈췄다. 맨 아래에 머무는 동안에는 마지막 말이 위로 지나간 뒤로 바뀔 것이 없으므로, 답이 길어져도 맞추지 않는다.
--- 스크롤바 위치에 맞춘 점은 답이 길어질 때마다 자리가 바뀐다.
local function settled()
	if away or stale and (followBar or passed(offset, ABOVE_LINE_PX) < #prompts) then
		locate()
	end
end

local on_event: (ev: any, cx: WindowCx) -> ()

--- 보던 대화에서 구한 것을 지운다.
local function forget()
	chats += 1
	layout, sentText = "", ""
	tops, texts, unread, scrollable = {}, {}, 0, 0
	groups, marks, evenly, peeking = {}, {}, not followBar, false
	restyle("pin", "")
end

local function hide()
	if mounted then
		tern.ui.unmount("prompts")
		mounted, sentText, peeking = false, "", false
	end
end

function show()
	if not (box and #prompts > 0) then
		return hide()
	end
	if evenly then
		groups = group_sizes(#prompts, math.max(MIN_ROOM, (paneHeight / zoom - BACK_BUTTON_PX) // SLOT_PX))
	end
	local dots = if evenly then table.concat(groups, " ") else tostring(#prompts) -- 스크롤바에 맞출 때는 spread가 groups를 바꾼다
	local wanted = `{zoom} {box.left} {box.right} {box.railTop} {box.railHeight} {prompts[1]} {prompts[#prompts]} {dots}`
	if wanted ~= layout then
		layout, stale = wanted, true
		hurry()
		-- 구간을 다시 잡을 때까지 점은 마지막 말에 색이 켜져 있다(ui.css의 .latest). 상단 상자는 새 말이 뒤에 붙어도 그대로 맞는다.
		restyle("dots", "")
	end
	-- 화면 조각에는 위치를 직접 줄 수 없어 스타일로 준다. 여기서 준 길이는 Tern이 다시 확대한다.
	local rules = {
		`{AREA} \{ left: {box.left / zoom}px; top: {box.top / zoom}px; right: {box.right / zoom}px; bottom: {box.bottom / zoom}px; --waypoints-below: {box.below / zoom}px; \}`,
	}
	-- 탭의 끝에 닿은 칸은 그쪽 끝에 붙인다. 옆 칸이나 사이드바를 여닫거나 탭을 옮겨도, 다시 재기 전에 바로 맞는다(ui.css의 .area).
	local function stick(side: string, style: string)
		table.insert(rules, `:root:has({SHOWN_PANE}.agent.{side}) {AREA} \{ {style} \}`)
	end
	if edge then
		stick("edge-t", `top: {edge.top / zoom}px;`)
		stick("edge-l", `margin-left: {edge.left / zoom}px; --waypoints-start: waypoints-left;`)
		stick("edge-r", `margin-left: 0; right: {edge.right / zoom}px; --waypoints-start: none; --waypoints-across: waypoints-wide-right;`)
		stick("foot", `bottom: {edge.bottom / zoom}px; --waypoints-down: waypoints-tall-foot;`)
	end
	restyle("area", table.concat(rules, "\n"))
	local today = day_name(os.date("%m") :: string, os.date("%d") :: string)
	local words, times = {}, {}
	for index, id in prompts do
		local prompt = texts[id] or { text = "", day = today, time = "" }
		words[index] = prompt.text
		times[index] = if prompt.day == today then prompt.time else `{prompt.day} {prompt.time}`
	end
	local model: any = { chat = chats, prompts = prompts, groups = groups, evenly = evenly }
	local text = table.concat(words, "\n") .. table.concat(times, "\n")
	if text ~= sentText then
		sentText = text
		model.words, model.times = table.concat(words, "\n"), table.concat(times, "\n")
	end
	if mounted then
		tern.ui.update("prompts", model)
	else
		mounted = true
		tern.ui.mount("prompts", { slot = "overlay.panel", model = model, event = on_event })
	end
end

function measure()
	if measuring then
		measureAgain = true
		return
	end
	measuring, measureAgain = true, false
	local pane = shownPane
	ctl({ "dump", `{SHOWN_VIEW}, {RULER}, {PROBE}, .tn-stage, {SHOWN_PANE}` }, function(reply, _cx)
		measuring = false
		if pane ~= shownPane or measureAgain then
			return measure()
		end
		local view, rail, drawn, probe, stage, frame
		for _, element in if reply then reply.elements else {} do
			if string.find(element.path, "tv%-bar[^>]*$") then
				rail = element.rect
			elseif string.find(element.path, "grow") then
				drawn = element.rect
			elseif string.find(element.path, "probe") then
				probe = element.rect
			elseif string.find(element.path, "tn%-stage[^>]*$") then
				stage = element.rect
			elseif string.find(element.path, "tn%-pane[^>]*$") then
				frame = element.rect
			else
				view = element.rect
			end
		end
		if not (view and rail and rail[4] > 0) then
			box = nil
			return show()
		end
		if drawn then
			zoom = drawn[4] / RULER_PX
		end
		if probe then -- 탭을 옮긴 직후에는 스크롤 신호가 아직 오지 않았을 수 있다
			offset, share = probed(probe)
		end
		local viewport = reply.header.viewport
		box = {
			left = view[1],
			top = view[2],
			right = viewport.width - view[1] - view[3],
			bottom = viewport.height - view[2] - view[4],
			below = view[2] + view[4] - rail[2] - rail[4], -- 스크롤바 아래에 있는 입력 칸의 높이
			railTop = rail[2] + 2, -- Tern이 막대 안쪽 위아래로 2px씩 띄운다
			railHeight = rail[4] - 4,
		}
		paneHeight = view[4] - box.below
		if stage and frame then -- 칸들이 놓이는 바탕에서 구한다. 탭을 옮기는 도중에 이전 칸을 쟀어도 이 값은 맞는다.
			edge = {
				left = view[1] - frame[1] + stage[1] + stage[3] - viewport.width,
				top = view[2] - frame[2] + stage[2],
				right = frame[1] + frame[3] - view[1] - view[3] + viewport.width - stage[1] - stage[3],
				bottom = frame[2] + frame[4] - view[2] - view[4] + viewport.height - stage[2] - stage[4],
			}
		end
		show()
		if mounted and #tops == 0 then -- 상자가 아직 없다. 스크롤이 멈추기를 기다리지 않고 묻는다.
			locate_now()
		elseif mounted and (stale or away) then
			locate()
		end
	end)
end

--- 상단 상자에 보일 글을 최근 말부터 나눠 읽는다. 한꺼번에 읽으면 50ms 제한을 넘는다.
local function read_texts(cx: WindowCx)
	for index = unread, math.max(1, unread - TEXTS_AT_ONCE + 1), -1 do
		texts[prompts[index]] = read_prompt(cx, shownPane :: number, prompts[index])
	end
	unread = math.max(0, unread - TEXTS_AT_ONCE)
	if unread == 0 or reading then
		return
	end
	reading = tern.timer(0, function(nextCx)
		reading = nil
		if unread > 0 then
			read_texts(assert(nextCx))
			if unread == 0 then
				show()
			end
		end
	end)
end

--- 보는 대화나 내 말이 바뀌었는지 확인하고, 바뀌었으면 true를 돌려준다. 그때는 부른 쪽이 measure로 자리를 다시 잰다.
local function refresh(cx: WindowCx): boolean
	local pane = cx.session:focused()
	local size = if pane then chat_size(cx, pane) else nil
	if not (pane and size) then
		shownPane, prompts, unread = nil, {}, 0 -- 비우지 않으면 뒤늦게 끝난 일이 옮겨 간 칸에 보던 대화의 점을 그린다
		hide()
		return false
	end
	local info: any = cx.session:pane(pane)
	if (info.busy == true) ~= busy then
		busy, stale = not busy, true
		if mounted then
			locate()
		end
	end
	local tab = cx.session:layout(cx.session:tab_of(pane) or 0)
	local nowTiling = if tab then tern.json.encode(tab.root) else ""
	local shifted = nowTiling ~= tiling -- 옆 칸과 자리를 바꾸면 크기가 그대로라 감지 요소가 모른다
	tiling = nowTiling
	local moved = pane ~= shownPane
	local startedAt = tern.now()
	if not moved and (size == seenSize or startedAt < nextListAt) then
		return shifted
	end
	local found = list_prompts(cx, pane)
	seenSize = size
	nextListAt = startedAt + (tern.now() - startedAt) * 100 -- 답이 쓰이는 동안에도 화면 시간의 1%까지만 쓴다
	if not moved and #found == #prompts and found[#found] == prompts[#prompts] then
		return shifted
	end
	local seat = if moved then seats[pane] else nil
	if moved or #found < #prompts or found[1] ~= prompts[1] then -- 새 말이 뒤에 붙은 것이 아니면 처음부터 다시 그린다
		if not seat then -- 기억해 둔 것이 있으면 바로 이어서 그린다. 떼었다 붙이면 그동안 점과 상자가 사라져 보인다.
			hide()
		end
		forget()
	end
	shownPane, prompts, unread, peeking = pane, found, #found, false
	read_texts(cx)
	if seat then
		box, paneHeight = seat.box, seat.height
		show()
		if seat.count == #prompts and seat.last == prompts[#prompts] then
			tops, marks, topsChanged = seat.tops, seat.marks, true
			place(seat.now, seat.total, true)
		end
	end
	return true
end

--- `target`번째 내 말이 상단 상자 바로 아래에 오게 스크롤한다. 비우면 상자가 보여 주는 말이다.
local function jump(target: number?)
	if jumping or not box then
		return
	end
	jumping = true
	set_mode("frozen jumping")
	local pane, area = shownPane, box
	local before: number? = nil -- 출발할 때 끝까지의 거리
	local approach: (left: number) -> ()

	--- `from`에서 `index`번째 말까지 움직이고, 도착하면 맞게 왔는지 확인한다. 이미 제자리면 움직이지 않고 false를 돌려준다.
	local function go(index: number, from: number, total: number, left: number): boolean
		target, before = index, before or total
		local goal = math.clamp(tops[index] - LANDING_LINE_PX * zoom, 0, math.max(0, total))
		place(goal, total)
		if left == 0 or math.abs(goal - from) < 2 then
			return false
		end
		wheel(area, goal - from, function()
			approach(left - 1)
		end)
		return true
	end

	--- 말의 실제 위치를 읽어 제자리에 올 때까지 다시 맞춘다. 처음 그려진 답은 높이가 달라져 말이 밀리고,
	--- 답이 쓰이는 중에 맨 아래에서 출발하면 길어진 만큼 벗어난다.
	function approach(left)
		look(if left < MAX_JUMP_STEPS and target then target else nearest(), function(now, total, first, last)
			local index = target or passed(now or offset, ABOVE_LINE_PX)

			local function finish()
				jumping = false
				if left < MAX_JUMP_STEPS - 1 or math.abs(total - (before or total)) > 2 then -- 대화의 높이가 바뀌는 중이다. 멈출 때까지 상자를 고정해 둔다.
					set_mode("frozen")
					calm()
				else
					set_mode("")
				end
				carry(0)
				locate()
			end

			local drawn = first <= index and index <= last
			if shownPane ~= pane or index == 0 then
				finish()
			elseif now and tops[index] and (drawn or left == MAX_JUMP_STEPS) then
				if not go(index, now, total, left) then
					finish()
				end
			else -- 위치를 아직 모르거나, 어림한 곳에서 멀어 그려지지 않았다
				ctl({ "state" }, function(state, cx)
					if shownPane == pane and estimate(state) and go(index, offset, total, left) then
						return
					end
					finish()
					if not state then
						cx:toast("error", t("jump_failed"), t("jump_failed_why"))
					end
				end)
			end
		end)
	end

	-- 창 명령으로 묻는 데 0.1초가 걸리므로, 위치를 이미 알면 묻지 않고 바로 움직인다. 틀렸으면 도착해서 확인할 때 바로잡는다.
	-- 답이 쓰이는 동안에는 아래쪽만 길어지므로 앞의 말의 위치는 그대로 맞는다.
	-- 상자를 누른 때는, 방금 스크롤해서 상자가 가리키는 말이 아직 확실하지 않으면 먼저 묻는다.
	local index = target or if away then 0 else passed(offset, ABOVE_LINE_PX)
	local known = tops[index] ~= nil and (busy or not stale)
	if not (known and go(index, offset, if offset > NEAR_TOP_PX then offset / share else scrollable, MAX_JUMP_STEPS)) then
		approach(MAX_JUMP_STEPS)
	end
end

function on_event(ev, cx)
	if ev.ev == "climb" then
		jump()
	elseif ev.ev == "jump" then
		local index = table.find(prompts, ev.value) -- 누르는 사이 대화가 바뀌었으면 없다
		if index then
			jump(index)
		end
	elseif ev.ev == "wheel" then
		calm()
		carry(tonumber(ev.value) or 0)
	elseif ev.ev == "scrolled" then
		scrolled(ev.value)
	elseif ev.ev == "settled" then
		settled()
	elseif ev.ev == "resized" then -- 처음 그린 직후에도 온다. 확대 비율은 그때 알게 된다.
		local height = tonumber(ev.value)
		if box and height then
			paneHeight = height - box.below
			show()
		end
		if resizing then
			resizing:cancel()
		end
		resizing = tern.timer(SETTLE_MS, function()
			resizing = nil
			measure()
		end)
	elseif ev.ev == "leave" then
		peeking = false
		if held then
			held, topsChanged = false, true
			locate()
		end
	elseif ev.ev == "peek" and shownPane then
		peeking = true
		local rows = {}
		for _, id in string.split(ev.value, " ") do
			local prompt = read_prompt(cx, shownPane, id)
			if prompt then
				table.insert(rows, { id = id, text = prompt.text, day = prompt.day, time = prompt.time })
			end
		end
		tern.ui.update("prompts", { tip = { slot = ev.key, rows = rows } })
	end
end

for _, name in { "focus", "tab_created", "tab_closed", "pane_created", "pane_closed", "split_resized", "zoom_changed" } do
	(tern.on :: any)(name, function(_ev: any, cx: WindowCx)
		refresh(cx)
		for id in seats do -- 닫은 칸의 기록을 지운다. `tern close`로 닫으면 닫힘 신호가 오지 않아, 신호마다 남아 있는 칸인지 묻는다.
			if not cx.session:pane(id) then
				seats[id] = nil
			end
		end
		if shownPane then
			measure()
		end
	end)
end

tern.command({
	id = "layout",
	title = t("layout"),
	available = function()
		return shownPane ~= nil
	end,
	run = function(cx)
		followBar = not followBar
		tern.kv.set("layout", if followBar then "scrollbar" else nil)
		shownPane = nil -- 대화를 새로 연 것처럼 처음부터 그린다
		refresh(cx)
		measure()
	end,
})

-- 점 줄이 대신하므로 Tern이 그리는 짧은 줄 표시는 감춘다. 스크롤바는 그대로 쓸 수 있다.
-- 점 줄이 화면에 있을 때만 감추므로, 점 줄이 오류로 멈추면 Tern의 원래 표시가 돌아온다.
-- 지금 보는 대화의 스크롤에는 이름을 붙여, 점 줄(ui.css)이 스크롤을 따라 바뀌게 한다.
-- 대화 칸과 칸들이 놓이는 바탕(.tn-stage)에는 길이가 20000px인 보이지 않는 글자를 하나씩 깔고, 그 스크롤에도 이름을 붙인다.
-- 끝까지 스크롤할 거리는 20000px에서 칸의 크기를 뺀 것이라, ui.css의 .area가 여기서 칸의 크기를 바로 읽는다.
-- omp가 대화 칸 안에 띄우는 창(모델 고르기, 설정)은 이 화면 조각보다 아래에 그려진다. 그 창이 떠 있는 동안에는 상자와 점을 숨긴다.
tern.css(
	"marks",
	[[
:root:has(.plugin-mount[data-plugin='waypoints'] .dots) .tn-pane.agent.on .tv-bar { -stencil-rail-mark: transparent; -stencil-rail-lit: transparent; }
:root { timeline-scope: --waypoints, --waypoints-stage, --waypoints-wide, --waypoints-tall; }
.tn-pane.agent.on:not(.off, .leaving) > .tn-body > .tv { scroll-timeline-name: --waypoints; }
.tn-stage::before, .tn-pane.agent.on:not(.off, .leaving) > .tn-body::before {
	content: ".";
	position: absolute;
	inset: 0;
	overflow: hidden;
	opacity: 0;
	pointer-events: none;
	white-space: pre;
	font-size: 1px;
	line-height: calc(20000px * var(--tn-zoom, 1));
	letter-spacing: calc(20000px * var(--tn-zoom, 1));
}
.tn-stage::before { scroll-timeline-name: --waypoints-stage; scroll-timeline-axis: x; }
.tn-pane.agent.on:not(.off, .leaving) > .tn-body::before { scroll-timeline-name: --waypoints-wide, --waypoints-tall; scroll-timeline-axis: x, y; }
:root:has(.tn-pane.agent.on:not(.off).tn-surface-modal) .plugin-mount[data-plugin='waypoints'] .area { visibility: hidden; }
]]
)

local function poll(cx: WindowCx?)
	tern.timer(POLL_MS, poll)
	if refresh(assert(cx)) then
		measure()
	end
end
tern.timer(0, poll)
