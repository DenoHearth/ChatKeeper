-- ChatKeeper
--
-- The default chat frames are wiped on /reload, logout and disconnect. This
-- addon records every line each chat frame receives into SavedVariables and
-- prints them back the next time you log in, so the window still has its
-- history instead of starting empty.
--
-- How it works: ChatFrameN:AddMessage is hooked (post-hook, so the message is
-- displayed normally first), the text plus its colour and a real-clock
-- timestamp are appended to a per-frame ring, and on PLAYER_LOGIN the stored
-- lines are re-printed with a dimmed timestamp and a separator.
--
-- Restored lines are text only. Item/spell/player links inside them still work
-- because the raw |H...|h escape sequence is stored verbatim, but anything a
-- line carried outside its text (a chat-type id used by right-click menus, the
-- "click to whisper" behaviour on the player name) is not recoverable through
-- AddMessage and is therefore lost on restored lines. Live lines are untouched.

local MAX_LINES = 250          -- per chat frame; caps the SavedVariables size
local MAX_AGE = 3 * 24 * 3600  -- drop anything older than 3 days on load
local COMBAT_LOG_FRAME = 2     -- never restored: Blizzard rebuilds this one

local ChatKeeper = {}
_G.ChatKeeper = ChatKeeper

local restoring = false        -- guard so restored lines are not re-recorded
local hooked = {}

local Default_Settings = {
	enabled = true,
	showTimestamps = true,
	maxLines = MAX_LINES,
}

local function CopyDefaults(src, dst)
	for k, v in pairs(src) do
		if dst[k] == nil then
			dst[k] = v
		end
	end
end

local function InitDB()
	ChatKeeperDB = ChatKeeperDB or {}
	ChatKeeperDB.settings = ChatKeeperDB.settings or {}
	CopyDefaults(Default_Settings, ChatKeeperDB.settings)
	ChatKeeperDB.frames = ChatKeeperDB.frames or {}
end

local function Print(msg)
	DEFAULT_CHAT_FRAME:AddMessage("|cff30cc30Chat|r|cffffcc00Keeper|r: "..msg)
end

local function GetFrameLog(index)
	ChatKeeperDB.frames[index] = ChatKeeperDB.frames[index] or {}
	return ChatKeeperDB.frames[index]
end

local function Record(index, text, r, g, b)
	if restoring then return end
	if not ChatKeeperDB.settings.enabled then return end
	if type(text) ~= "string" or text == "" then return end
	if index == COMBAT_LOG_FRAME then return end

	local log = GetFrameLog(index)
	tinsert(log, {
		t = text,
		r = r,
		g = g,
		b = b,
		time = time(),
	})

	local limit = ChatKeeperDB.settings.maxLines or MAX_LINES
	while #log > limit do
		tremove(log, 1)
	end
end

local function HookFrame(index)
	local frame = getglobal("ChatFrame"..index)
	if not frame or hooked[index] then return end
	hooked[index] = true
	hooksecurefunc(frame, "AddMessage", function(self, text, r, g, b)
		Record(index, text, r, g, b)
	end)
end

local function RestoreFrame(index)
	local frame = getglobal("ChatFrame"..index)
	local log = ChatKeeperDB.frames[index]
	if not frame or not log or #log == 0 then return 0 end
	if index == COMBAT_LOG_FRAME then return 0 end

	local now = time()
	local shown = 0

	restoring = true
	for _, line in ipairs(log) do
		if not line.time or (now - line.time) <= MAX_AGE then
			local text = line.t
			if ChatKeeperDB.settings.showTimestamps and line.time then
				text = "|cff808080"..date("%H:%M", line.time).."|r "..text
			end
			frame:AddMessage(text, line.r, line.g, line.b)
			shown = shown + 1
		end
	end
	if shown > 0 then
		frame:AddMessage("|cff808080--- end of previous session ---|r", 0.5, 0.5, 0.5)
	end
	restoring = false

	return shown
end

local function PruneOld()
	local now = time()
	for index, log in pairs(ChatKeeperDB.frames) do
		local kept = {}
		for _, line in ipairs(log) do
			if not line.time or (now - line.time) <= MAX_AGE then
				tinsert(kept, line)
			end
		end
		ChatKeeperDB.frames[index] = kept
	end
end

function ChatKeeper:Restore()
	local total = 0
	for i = 1, NUM_CHAT_WINDOWS do
		total = total + RestoreFrame(i)
	end
	return total
end

function ChatKeeper:Wipe()
	ChatKeeperDB.frames = {}
	Print("stored history cleared.")
end

-- PLAYER_LOGIN fires after the chat frames exist, but other addons (and
-- Blizzard's own chat setup) can still write during that same frame, so the
-- restore is pushed one OnUpdate tick later to land above their output.
local delay = CreateFrame("Frame")
local waited = 0
local function ScheduleRestore()
	delay:SetScript("OnUpdate", function(self, elapsed)
		waited = waited + elapsed
		if waited < 0.5 then return end
		self:SetScript("OnUpdate", nil)

		PruneOld()
		local restored = ChatKeeper:Restore()

		-- Recording only starts after the restore, so the replayed lines are
		-- not written back into the log a second time.
		for i = 1, NUM_CHAT_WINDOWS do
			HookFrame(i)
		end

		if restored > 0 then
			Print(string.format("restored |cffffcc00%d|r lines from your last session.", restored))
		end
	end)
end

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:RegisterEvent("PLAYER_LOGIN")
eventFrame:SetScript("OnEvent", function(self, event, addonName)
	if event == "ADDON_LOADED" and addonName == "ChatKeeper" then
		InitDB()
	elseif event == "PLAYER_LOGIN" then
		InitDB()
		ScheduleRestore()
	end
end)

local function PrintHelp()
	Print("Commands:")
	DEFAULT_CHAT_FRAME:AddMessage("  |cffffcc00/chatkeeper on|r / |cffffcc00off|r - turn saving on or off")
	DEFAULT_CHAT_FRAME:AddMessage("  |cffffcc00/chatkeeper time|r - toggle the timestamp on restored lines")
	DEFAULT_CHAT_FRAME:AddMessage("  |cffffcc00/chatkeeper lines <n>|r - lines kept per window (now "..(ChatKeeperDB.settings.maxLines or MAX_LINES)..")")
	DEFAULT_CHAT_FRAME:AddMessage("  |cffffcc00/chatkeeper clear|r - wipe the stored history")
	DEFAULT_CHAT_FRAME:AddMessage("  |cffffcc00/chatkeeper status|r - what is stored right now")
end

SLASH_CHATKEEPER1 = "/chatkeeper"
SLASH_CHATKEEPER2 = "/ck"
SlashCmdList["CHATKEEPER"] = function(msg)
	msg = strlower(msg or "")
	local cmd, arg = string.match(msg, "^(%S*)%s*(.-)$")

	if cmd == "on" then
		ChatKeeperDB.settings.enabled = true
		Print("saving |cff30cc30enabled|r.")
	elseif cmd == "off" then
		ChatKeeperDB.settings.enabled = false
		Print("saving |cffff5555disabled|r. Already-stored lines are kept.")
	elseif cmd == "time" then
		ChatKeeperDB.settings.showTimestamps = not ChatKeeperDB.settings.showTimestamps
		Print("timestamps on restored lines: "..(ChatKeeperDB.settings.showTimestamps and "|cff30cc30on|r" or "|cffff5555off|r"))
	elseif cmd == "lines" then
		local n = tonumber(arg)
		if not n or n < 10 then
			Print("give a number of 10 or more, e.g. |cffffcc00/chatkeeper lines 400|r")
		else
			ChatKeeperDB.settings.maxLines = math.floor(n)
			Print("keeping up to |cffffcc00"..math.floor(n).."|r lines per window.")
		end
	elseif cmd == "clear" then
		ChatKeeper:Wipe()
	elseif cmd == "status" then
		local total = 0
		for _, log in pairs(ChatKeeperDB.frames) do
			total = total + #log
		end
		Print(string.format("saving %s, %d lines stored, limit %d per window.",
			ChatKeeperDB.settings.enabled and "|cff30cc30on|r" or "|cffff5555off|r",
			total, ChatKeeperDB.settings.maxLines or MAX_LINES))
	else
		PrintHelp()
	end
end
