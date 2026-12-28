--!strict
-- 지금 보는 omp 대화에서 내 말을 모아 상단 상자와 점 줄(ui.luau)로 보여 주고, 누르면 그 위치로 스크롤한다.
-- 플러그인 함수에는 칸의 화면 위치와 스크롤이 없다. 위치를 재고 스크롤을 옮기는 일만 Tern의 창 명령(tern ctl)으로 하고,
-- 크기나 스크롤이 바뀐 것은 화면 조각의 감지 요소(ui.luau의 watch)가 알려 준다.

local t = tern.i18n.t

type Prompt = { text: string, day: string, time: string }
type Box = { left: number, top: number, right: number, bottom: number, height: number, railTop: number, railHeight: number }

local POLL_MS = 1000
local TEXT_CHARS = 300 -- 상단 상자를 채우고 남는 길이. 붙여 넣은 긴 글을 통째로 다듬으면 창이 멈칫한다.
local LANDING_GAP_PX = 18 -- 이동한 말과 상단 상자 사이
local MAX_JUMP_STEPS = 8
local CTL_TIMEOUT_MS = 5000
local SETTLE_MS = 200 -- 창 크기를 바꾸거나 스크롤하는 동안에는 재지 않고, 멈춘 뒤에 한 번 잰다
local SHOWN_PANE = ".tn-pane.on:not(.off)"
local LAST = ".plugin-mount[data-plugin='waypoints'] .last"
local RULER = ".plugin-mount[data-plugin='waypoints'] .grow div"
local RULER_PX = 20000 -- ui.css의 .grow div 높이. 그려진 높이와 견줘 Tern의 화면 확대 비율을 안다.
local SLOT_PX = 24 -- 점 하나가 차지하는 높이(ui.css의 .slot)
local BACK_BUTTON_PX = 27 -- 점 줄 아래에 비우는 높이(ui.css의 .dots)
local GROUP_SIZE = 5
local MIN_ROOM = 6 -- group_sizes가 답을 낼 수 있는 가장 적은 자리
local READING_LINE_PX = 60 -- 칸의 위에서 여기까지 올라온(말풍선 위 여백 기준) 마지막 말을 읽는 중으로 본다. 눌러서 이동한 말은 이보다 위에 멈춘다.
local LOCATE_MS = 2000 -- 올라가서 읽는 동안 아래에서 답이 길어질 때 구간을 다시 잡는 간격

local shownPane: number? = nil
local prompts: { string } = {} -- 대화에 그려진 순서대로 내 말의 번호. 글은 필요할 때만 읽는다(한꺼번에 읽으면 50ms 제한을 넘는다).
local last: Prompt? = nil
local seenSize = -1 -- 목록을 마지막으로 읽었을 때 대화의 항목 수
local nextListAt = 0
local box: Box? = nil
local zoom = 1 -- Tern이 화면 조각을 확대하는 비율(글자 크기에 따라 다르다). 한 번 그린 뒤에야 잴 수 있어, 잰 값을 다음에도 쓴다.
local paneHeight = 0 -- 점 줄이 들어갈 높이. 창 크기를 바꾸는 동안에는 화면 조각이 먼저 알려 준다.
local layout = "" -- 점마다 맡은 말. 바뀌면 읽는 위치의 구간을 다시 잡는다.
local groups: { number } = {}
local offset, share = 0, 1 -- 대화를 맨 위에서 스크롤한 거리와 비율
local scrollable = 0 -- 구간을 잡았을 때 끝까지 스크롤하는 거리
local stale = true -- 대화 길이나 점이 바뀌어 구간을 다시 잡아야 한다
local nextLocateAt = 0
local locating: TimerHandle? = nil -- 예약한 locate
local sheets: { [string]: string } = {}
local mounted = false
local measuring = false
local measureAgain = false
local resizes = 0
local jumping = false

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
	local texts: { any }, times: { any } = {}, {}
	gather(tree.main, "md", nil, texts)
	gather(tree.main, "text", "omp.user.time", times)
	local words = {}
	for _, node in texts do
		table.insert(words, (node.p and node.p.text) or "")
	end
	local text = table.concat(words, " ")
	local cut = utf8.offset(text, TEXT_CHARS + 1)
	text = string.gsub(string.gsub(if cut then string.sub(text, 1, cut - 1) else text, "%s+", " "), "^ ", "")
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

--- 점마다 색이 켜질 스크롤 구간을 스타일로 준다. 스크롤하는 동안 켜고 끄는 일은 Tern이 한다(ui.css의 waypoints-here).
--- `offsets`는 대화 맨 위에서 말마다의 거리다.
local function place(offsets: { number })
	local count = #prompts
	local function starts(index: number): number
		if index == 1 then -- 첫 말보다 위(omp 로고)를 볼 때도 첫 점을 켠다
			return 0
		elseif index > count then
			return 10000000
		end
		-- 끝의 짧은 말들은 더 스크롤할 수 없어 읽는 선까지 올라오지 못한다. 맨 아래에 닿기 전 24px마다 하나씩 켠다.
		local start = math.min(offsets[index] - READING_LINE_PX * zoom, scrollable - 2 - 24 * (count - index))
		return math.max(0, start) / zoom -- 여기서 준 길이는 Tern이 다시 확대한다
	end
	local rules = {}
	local first = 1
	for index, size in groups do
		local from, to = starts(first), starts(first + size)
		if first == count then -- 마지막 말은 다른 말을 읽는 구간에서 색을 끈다
			from, to = 0, from
		end
		table.insert(
			rules,
			`.plugin-mount[data-plugin='waypoints'] .slot:nth-of-type({index}) .dot::before \{ animation-range: {from}px {to}px; \}`
		)
		first += size
	end
	restyle("reading", table.concat(rules, "\n"))
end

--- 말마다의 위치는 Tern 스크롤바의 표시에만 있다. 대화 길이나 점이 바뀌었을 때만 창 명령으로 읽는다.
local function locate()
	if locating then
		return
	end
	locating = tern.timer(math.max(SETTLE_MS, nextLocateAt - tern.now()), function()
		locating = nil
		nextLocateAt = tern.now() + LOCATE_MS
		local asked = layout
		ctl({ "state" }, function(state, _cx)
			local focused = state and state.focused
			local marks = focused and focused.rail and focused.rail.marks
			local thumb = focused and focused.rail and focused.rail.thumb
			if not (box and marks and thumb and focused.id == shownPane and asked == layout) then
				return
			end
			local view = box.railHeight + 4 -- 막대의 높이가 곧 대화가 보이는 높이다
			scrollable = if offset > 100
				then offset * (box.railHeight - thumb[2]) / (thumb[1] - box.railTop)
				else view * (box.railHeight / thumb[2] - 1) -- 맨 위 근처에서는 나눌 값이 너무 작아 손잡이 길이로 구한다
			local offsets = {}
			for index = 1, #prompts do
				local mark = marks[#marks - #prompts + index] -- 오래된 표시가 빠질 수 있어 끝에서부터 센다
				offsets[index] = if mark then (mark - box.railTop) / box.railHeight * (scrollable + view) else 0
			end
			stale = false
			place(offsets)
		end)
	end)
end

--- 화면 조각이 스크롤 신호로 보낸 값(ui.luau의 watch). 너비는 스크롤한 거리, 높이는 아래에 남은 비율이고 1px씩 더해져 있다.
local function scrolled(value: string)
	local size, rest = string.match(value, "^(%S+) (%S+)$")
	local was = offset
	offset = (tonumber(size) or 1) - 1
	share = 1 - ((tonumber(rest) or 1) / zoom - 1) / 1000000
	if math.abs(offset - share * scrollable) > 16 then -- 한 줄 넘게 어긋났다. 맨 위에서는 늘 0이라 알 수 없으므로 기억해 둔다.
		stale = true
	end
	if locating and math.abs(offset - was) > 1 then
		locating:cancel() -- 다시 움직인다. 멈추면 settled가 새로 예약한다.
		locating = nil
	end
end

--- 스크롤이 멈췄다. 맨 아래에서 답이 길어지는 동안에는 마지막 말에 색이 켜져 있으므로 구간을 다시 잡지 않고 기다린다.
local function settled()
	if stale and share < 0.9999 then
		locate()
	end
end

local on_event: (ev: any, cx: WindowCx) -> ()

local function hide()
	if mounted then
		tern.ui.unmount("prompts")
		mounted = false
		layout = ""
	end
end

local measure: () -> ()

local function show()
	if not (box and last) then
		return hide()
	end
	groups = group_sizes(#prompts, math.max(MIN_ROOM, (paneHeight / zoom - BACK_BUTTON_PX) // SLOT_PX))
	local wanted = `{zoom} {prompts[1]} {prompts[#prompts]} {table.concat(groups, " ")}`
	if wanted ~= layout then
		layout, stale = wanted, true
		restyle("reading", "") -- 구간을 다시 잡을 때까지는 마지막 말에 색이 켜져 있다(ui.css의 .latest)
		locate()
	end
	-- 화면 조각에는 위치를 직접 줄 수 없어 스타일로 준다. 여기서 준 길이는 Tern이 다시 확대한다.
	restyle(
		"area",
		`.plugin-mount[data-plugin='waypoints'] .area \{ left: {box.left / zoom}px; top: {box.top / zoom}px; right: {box.right / zoom}px; bottom: {box.bottom / zoom}px; \}`
	)
	local today = day_name(os.date("%m") :: string, os.date("%d") :: string)
	local model = {
		prompts = prompts,
		groups = groups,
		last = last.text,
		lastAt = if last.day == today then last.time else `{last.day} {last.time}`,
	}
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
	ctl({ "dump", `{SHOWN_PANE} > .tn-body > .tv, {SHOWN_PANE} .tv-bar, {RULER}` }, function(reply, _cx)
		measuring = false
		if pane ~= shownPane or measureAgain then
			return measure()
		end
		local view, rail, drawn
		for _, element in if reply then reply.elements else {} do
			if string.find(element.path, "tv%-bar[^>]*$") then
				rail = element.rect
			elseif string.find(element.path, "grow") then
				drawn = element.rect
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
		local viewport = reply.header.viewport
		box = {
			left = view[1],
			top = view[2],
			right = viewport.width - view[1] - view[3],
			bottom = viewport.height - rail[2] - rail[4],
			height = view[4],
			railTop = rail[2] + 2, -- Tern이 막대 안쪽 위아래로 2px씩 띄운다
			railHeight = rail[4] - 4,
		}
		paneHeight = viewport.height - box.top - box.bottom
		show()
	end)
end

local function refresh(cx: WindowCx)
	local pane = cx.session:focused()
	local size = if pane then chat_size(cx, pane) else nil
	if not (pane and size) then
		shownPane = nil
		return hide()
	end
	local moved = pane ~= shownPane
	local startedAt = tern.now()
	if not moved and (size == seenSize or startedAt < nextListAt) then
		return
	end
	local found = list_prompts(cx, pane)
	seenSize = size
	nextListAt = startedAt + (tern.now() - startedAt) * 100 -- 답이 쓰이는 동안에도 화면 시간의 1%까지만 쓴다
	if not moved and #found == #prompts and found[#found] == prompts[#prompts] then
		return
	end
	shownPane, prompts = pane, found
	last = if #found > 0 then read_prompt(cx, pane, found[#found]) else nil
	if moved then
		hide()
	end
	measure()
end

--- `index`번째 내 말이 상단 상자 바로 아래에 올 때까지 스크롤한다.
--- Tern은 화면 근처의 말만 그리므로, 멀면 스크롤바의 표시로 어림해 다가가고 그려지면 실제 위치를 읽어 맞춘다.
local function jump(index: number)
	if jumping or not box then
		return
	end
	jumping = true
	local pane, area, id = shownPane, box, prompts[index]
	local fromEnd = #prompts - index -- 오래된 표시가 빠질 수 있어 끝에서부터 센다
	local linePx = 17 * zoom
	local lastTop, lastPx = nil :: number?, 0

	local function scroll(px: number, again: () -> ())
		local lines = math.round(px / linePx)
		lastPx = lines * linePx
		if lines == 0 then
			jumping = false
		else
			ctl({ "scroll", tostring(lines) }, again)
		end
	end

	local function settle(left: number, lastY: number?, approach: () -> ())
		ctl({ "dump", `{SHOWN_PANE} [data-id='{id}'], {LAST}` }, function(reply, _cx)
			local prompt, header
			for _, element in if reply then reply.elements else {} do
				if string.find(element.path, "button%.last$") then
					header = element.rect
				else
					prompt = element.rect
				end
			end
			if not (prompt and header) then
				return approach()
			end
			local y = prompt[2]
			if left == 0 or y == lastY then -- 맨 위나 맨 아래에서는 더 움직이지 않는다
				jumping = false
				return
			end
			scroll(header[2] + header[4] + LANDING_GAP_PX - y, function()
				settle(left - 1, y, approach)
			end)
		end)
	end

	local function step(left: number)
		ctl({ "state" }, function(state, cx)
			local focused = state and state.focused
			local thumb = focused and focused.rail.thumb
			local marks = focused and focused.rail.marks
			local mark = marks and marks[#marks - fromEnd]
			if left == 0 or not (thumb and mark) or focused.id ~= pane then
				jumping = false
				if not state then
					cx:toast("error", t("jump_failed"), t("jump_failed_why"))
				end
				return
			end
			for _, shown in state.panes do
				if shown.id == pane then
					linePx = area.height / shown.rows
				end
			end
			-- 아주 긴 대화에서는 손잡이가 최소 길이로 그려져 전체 높이를 알 수 없다. 두 번째부터는 움직인 거리로 구한다.
			local top, length = thumb[1], thumb[2]
			local hiddenPx = area.railHeight * area.railHeight / length - area.railHeight
			if lastTop and top ~= lastTop then
				hiddenPx = (area.railHeight - length) * math.abs(lastPx / (top - lastTop))
			end
			lastTop = top
			local scrolled = (top - area.railTop) / (area.railHeight - length) * hiddenPx
			local wanted = (mark - area.railTop) / area.railHeight * (hiddenPx + area.railHeight)
			scroll(scrolled - wanted, function()
				settle(MAX_JUMP_STEPS, nil, function()
					step(left - 1)
				end)
			end)
		end)
	end
	settle(MAX_JUMP_STEPS, nil, function()
		step(MAX_JUMP_STEPS)
	end)
end

function on_event(ev, cx)
	if ev.ev == "jump" then
		local index = table.find(prompts, ev.value) -- 누르는 사이 대화가 바뀌었으면 움직이지 않는다
		if index then
			jump(index)
		end
	elseif ev.ev == "scrolled" then
		scrolled(ev.value)
	elseif ev.ev == "settled" then
		settled()
	elseif ev.ev == "resized" then -- 처음 그린 직후에도 온다. 확대 비율은 그때 알게 된다.
		paneHeight = tonumber(ev.value) or paneHeight
		show()
		resizes += 1
		local latest = resizes
		tern.timer(SETTLE_MS, function()
			if latest == resizes then
				measure()
			end
		end)
	elseif ev.ev == "peek" and shownPane then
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
		if shownPane then
			measure()
		end
	end)
end

-- 점 줄이 대신하므로 Tern이 그리는 짧은 줄 표시는 감춘다. 스크롤바는 그대로 쓸 수 있다.
-- 점 줄이 화면에 있을 때만 감추므로, 점 줄이 오류로 멈추면 Tern의 원래 표시가 돌아온다.
-- 지금 보는 대화의 스크롤에는 이름을 붙여, 점 줄(ui.css)이 스크롤을 따라 바뀌게 한다.
tern.css(
	"marks",
	[[
:root:has(.plugin-mount[data-plugin='waypoints'] .dots) .tn-pane.agent.on .tv-bar { -stencil-rail-mark: transparent; -stencil-rail-lit: transparent; }
:root { timeline-scope: --waypoints; }
.tn-pane.agent.on:not(.off) > .tn-body > .tv { scroll-timeline-name: --waypoints; }
]]
)

local function poll(cx: WindowCx?)
	tern.timer(POLL_MS, poll)
	refresh(assert(cx))
end
tern.timer(0, poll)
