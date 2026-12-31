--!strict
-- 대화나 창 크기가 바뀌면 chat·prompts·groups·evenly와 바뀐 글(words·times)이, 마우스를 올린 점의 글을 읽어 오면 tip만, 이동을 시작하거나 끝내거나 휠이 멈추면
-- mode만 온다.
type Row = { id: string, text: string, day: string, time: string }
type Tip = { slot: string, rows: { Row } }
type Model = { chat: number?, prompts: { string }, groups: { number }, evenly: boolean, words: string?, times: string?, tip: Tip?, mode: string? }
type Slot = { first: number, size: number } -- 점 하나가 맡은 말. size가 2 이상이면 큰 점이다.

local t = tern.i18n.t
local PREVIEW_COLUMNS = 52 -- 한글 26자, 영어 52자
local SENSORS = { "shrink", "grow", "probe", "back" } -- 쓰임은 watch에 있다

local width, height = 0, 0 -- 대화 칸의 크기
local mode = "" -- area의 상태(ui.css의 .frozen, .jumping)
local seen: { [string]: string } = {} -- probe와 back이 마지막으로 알린 값
local chat = 0 -- 몇 번째로 그리는 대화인지. 말의 번호는 대화마다 겹치므로 점의 이름에 함께 넣어, 대화가 바뀌면 점을 모두 새로 만든다.
local prompts: { string } = {}
local slots: { [string]: Slot } = {}
local opened: string? = nil -- 글을 보여 주는(또는 기다리는) 점
local rowIds: { [string]: string } = {} -- 목록의 줄 → 말 번호

local function preview(text: string): string
	local columns = 0
	for at, code in utf8.codes(text) do
		columns += if code < 0x1100 then 1 else 2 -- 한글, 한자, 그림 문자는 영어 글자의 두 배 폭이다
		if columns > PREVIEW_COLUMNS then
			return string.sub(text, 1, at - 1) .. "…"
		end
	end
	return text
end

local function close(ui: PaneUI)
	if opened then
		opened = nil
		rowIds = {}
		ui.remove("tip")
	end
end

local function open(ui: PaneUI, key: string)
	if opened == key then
		return
	end
	close(ui)
	opened = key
	local slot = slots[key]
	ui.el("tip", key, "div") -- 목록이 큰 점의 안쪽 요소여야 목록으로 가는 동안 열려 있다(ui.css의 -stencil-aim)
	ui.classes("tip", "tip")
	ui.send(key, "peek", table.concat(prompts, " ", slot.first, slot.first + slot.size - 1))
end

local function add_text(ui: PaneUI, key: string, parent: string, tag: string, class: string, text: string)
	ui.el(key, parent, tag)
	ui.classes(key, class)
	ui.text(key, text)
end

local function show_rows(ui: PaneUI, tip: Tip)
	if tip.slot ~= opened then
		return
	end
	local list = slots[tip.slot].size > 1
	local day = ""
	for index, row in tip.rows do
		local key = `row-{index}`
		if row.day ~= day then
			day = row.day
			add_text(ui, key .. "-day", "tip", "div", "day", day)
		end
		ui.el(key, "tip", if list then "button" else "div")
		ui.classes(key, "row")
		add_text(ui, key .. "-at", key, "span", "at", row.time)
		add_text(ui, key .. "-text", key, "span", "text", preview(row.text))
		if list then
			rowIds[key] = row.id
			ui.bind(key, "click")
		end
	end
	ui.classes("tip", if list then "tip on list" else "tip on")
	ui.anchor("tip", tip.slot, { side = "left", gap = 6, dismiss = false })
end

--- Tern은 칸의 크기나 대화의 스크롤이 바뀐 것을 알리지 않는다. 안쪽이 더 큰 보이지 않는 요소를 끝까지 스크롤해 두면,
--- 스크롤할 자리가 줄어들 때 위치가 밀리면서 scroll 신호가 새 크기와 함께 온다.
--- shrink는 칸이 작아질 때, grow는 커질 때 밀린다. probe의 안쪽 너비는 대화를 스크롤한 거리, 높이는 아래에 남은 비율이고
--- back은 그 반대라서(ui.css의 .probe), 스크롤이나 대화 길이가 어느 쪽으로 바뀌어도 하나는 밀린다.
local function watch(ui: PaneUI)
	for _, key in SENSORS do
		ui.scroll(key, 10000000, 10000000)
	end
end

local function draw_dots(ui: PaneUI, groups: { number })
	local order: { string } = {}
	local wanted: { [string]: Slot } = {}
	local first = 1
	local function add(size: number)
		local key = "slot-" .. string.gsub(`{chat}-{prompts[first]}`, "[^%w]", "-")
		table.insert(order, key)
		wanted[key] = { first = first, size = size }
		first += size
	end
	for _, size in groups do
		add(size)
	end

	if opened and not (wanted[opened] and slots[opened].size == wanted[opened].size) then
		close(ui)
	end
	for key in slots do
		if not wanted[key] then
			ui.remove(key)
		end
	end
	for index = #order, 1, -1 do
		local key, slot = order[index], wanted[order[index]]
		local dot = key .. "-dot"
		if not slots[key] then
			ui.el(key, "track", "div")
			ui.insert(key, "track", order[index + 1]) -- 묶음이 풀리면 새 점이 줄 가운데에 생긴다
			ui.classes(key, "slot")
			ui.attr(key, "data-first", tostring(slot.first)) -- window.luau가 이 번호로 점의 자리와 색을 정한다
			ui.bind(key, "pointerenter")
			ui.bind(key, "pointerleave")
			ui.bind(key, "wheel")
			ui.el(dot, key, "button")
			ui.bind(dot, "click")
		end
		-- aria-label을 쓰면 Tern이 설명 상자를 하나 더 띄운다. 화면 읽기 프로그램용 이름은 보이지 않는 글자로 넣는다.
		if slot.size > 1 then
			ui.text(dot, t("ui.group", { first = tostring(slot.first), last = tostring(slot.first + slot.size - 1) }))
			ui.attr(dot, "data-count", tostring(slot.size))
			ui.classes(dot, "dot group")
		else
			ui.text(dot, t("ui.dot", { index = tostring(slot.first) }))
			ui.classes(dot, if slot.first == #prompts then "dot latest" else "dot")
		end
	end
	slots = wanted
end

local function draw(ui: PaneUI, model: Model)
	if model.tip then
		return show_rows(ui, model.tip)
	elseif model.mode then
		mode = model.mode
		return ui.classes("area", "area " .. mode)
	end
	chat, prompts = model.chat or chat, model.prompts
	if model.words and model.times then
		ui.text("words", model.words)
		ui.text("times", model.times)
	end
	ui.classes("track", if model.evenly then "track" else "track spread")
	draw_dots(ui, model.groups)
	watch(ui) -- 글자가 커지면 안쪽도 커지기만 해서 신호가 오지 않는다
end

local function scrolled(ui: PaneUI, ev: PaneEvent)
	if ev.key == "probe" or ev.key == "back" then
		local now = `{ev.scrollWidth} {ev.scrollHeight}`
		if now ~= seen[ev.key] then
			seen[ev.key] = now
			watch(ui) -- back만 신호를 냈어도 이때 probe의 신호가 이어서 온다
			if ev.key == "probe" then
				ui.send("area", "scrolled", now)
			end
		else -- 신호는 움직이기 시작할 때와 멈췄을 때 온다. 값이 그대로면 멈춘 것이다.
			ui.send("area", "settled", "")
		end
	elseif ev.clientWidth ~= width or ev.clientHeight ~= height then
		width, height = ev.clientWidth or 0, ev.clientHeight or 0
		watch(ui)
		ui.send("area", "resized", tostring(height))
	end
end

return {
	mount = function(ui: PaneUI, model: Model)
		ui.el("area", "", "div")
		ui.classes("area", "area")
		for _, key in SENSORS do
			ui.el(key, "area", "div")
			ui.classes(key, if key == "back" then "sensor probe back" else `sensor {key}`)
			ui.el(key .. "-inside", key, "div")
			ui.bind(key, "scroll")
		end
		ui.el("catch", "area", "div")
		ui.classes("catch", "catch")
		ui.bind("catch", "wheel")
		ui.el("pin", "area", "button")
		ui.classes("pin", "pin")
		ui.attr("pin", "aria-label", t("ui.pin"))
		ui.bind("pin", "click")
		ui.bind("pin", "wheel")
		ui.el("veil", "pin", "div")
		ui.classes("veil", "veil")
		ui.el("slit", "pin", "div")
		ui.classes("slit", "slit")
		ui.el("reel", "slit", "div")
		ui.classes("reel", "reel")
		add_text(ui, "words", "reel", "div", "text", "")
		add_text(ui, "times", "reel", "div", "at", "")
		ui.el("dots", "area", "div")
		ui.classes("dots", "dots")
		ui.el("track", "dots", "div")
		draw(ui, model)
	end,
	update = draw,
	event = function(ui: PaneUI, ev: PaneEvent)
		local key = string.gsub(ev.key, "%-dot$", "")
		local slot = slots[key] -- 방금 묶여 사라진 점의 신호가 늦게 오면 없다
		if ev.ev == "scroll" then
			scrolled(ui, ev)
		elseif ev.ev == "pointerleave" then
			close(ui)
			ui.send("area", "leave", "")
		elseif ev.ev == "wheel" then
			if ev.target == "tip" or string.find(ev.target or "", "^row%-") then
				return -- 긴 목록은 휠로 넘겨 본다
			end
			if mode ~= "frozen jumping" then
				ui.classes("area", "area passing")
			end
			ui.send("area", "wheel", tostring(ev.dy))
		elseif ev.key == "pin" then
			ui.send(ev.key, "climb", "")
		elseif rowIds[ev.key] then
			ui.send(ev.key, "jump", rowIds[ev.key])
			close(ui) -- 좁은 칸에서는 목록이 방금 이동한 말을 가린다
			ui.send("area", "leave", "")
		elseif slot and (ev.ev == "pointerenter" or slot.size > 1) then
			open(ui, key)
		elseif slot then
			ui.send(ev.key, "jump", prompts[slot.first])
		end
	end,
}
