describe("LiveSync Manager", function()
	local dkjson = require "dkjson"
	local Manager = LoadModule("Ext/LiveSync/Manager")

	local START = 1700000000
	local CHAR_KEY = "poe2/Tester"
	local tmpCounter = 0
	local clockNow, tmpDir, api, fakeMain, madeDirs

	local function clock()
		return clockNow
	end

	local function advance(seconds)
		clockNow = clockNow + seconds
	end

	local function makeDir(path)
		table.insert(madeDirs, path)
		os.execute('mkdir -p "' .. path .. '"')
	end

	local function readFile(path)
		local file = io.open(path, "rb")
		if not file then
			return nil
		end
		local text = file:read("*a")
		file:close()
		return text
	end

	local function newFakeApi()
		local fake = {
			authToken = "token-1",
			refreshToken = "refresh-1",
			tokenExpiry = os.time() + 36000,
			ERROR_NO_AUTH = "No auth token",
			requests = { },
			updateMainCalls = 0,
			resetCalls = 0,
		}
		function fake:DownloadCharacter(realm, name, callback)
			table.insert(self.requests, { realm = realm, name = name, callback = callback })
		end
		function fake:DownloadCharacterList(realm, callback)
			self.listCallback = callback
		end
		function fake:UpdateMain()
			self.updateMainCalls = self.updateMainCalls + 1
			fakeMain.lastToken = self.authToken
			fakeMain.lastRefreshToken = self.refreshToken
		end
		function fake:ResetDetails()
			self.resetCalls = self.resetCalls + 1
			self.authToken = nil
			self.refreshToken = nil
			self.tokenExpiry = nil
			self:UpdateMain()
		end
		return fake
	end

	-- A minimal API answer; only the fields under test vary.
	local function charBody(opts)
		opts = opts or { }
		return dkjson.encode({
			character = {
				id = "0123456789abcdef",
				name = opts.name or "Tester",
				realm = "poe2",
				class = opts.class or "Witch",
				league = opts.league or "Standard",
				level = opts.level or 10,
				experience = opts.experience or 1000,
				equipment = { },
				jewels = { },
				skills = { },
				passives = { hashes = opts.hashes or { }, specialisations = { }, jewel_data = { } },
			},
		})
	end

	-- The clock jumps between frames here, so sleep detection is off unless a test turns it on.
	local function newManager(opts)
		opts = opts or { }
		return Manager.new(opts.main or fakeMain, {
			api = opts.api or api,
			now = clock,
			userPath = opts.userPath or tmpDir,
			makeDir = makeDir,
			sleepGap = opts.sleepGap or math.huge,
		})
	end

	local function lastRequest()
		return api.requests[#api.requests]
	end

	local function respond(body, errMsg)
		local request = lastRequest()
		assert.is_not_nil(request, "no request was made")
		request.callback(body, errMsg)
	end

	before_each(function()
		tmpCounter = tmpCounter + 1
		tmpDir = string.format("/tmp/livesync_manager_spec_%d_%d/", os.time(), tmpCounter)
		os.execute('rm -rf "' .. tmpDir .. '"')
		os.execute('mkdir -p "' .. tmpDir .. '"')
		madeDirs = { }
		clockNow = START
		fakeMain = { tree = main.tree, buildPath = tmpDir .. "Builds/", lastToken = "token-1", lastRefreshToken = "refresh-1" }
		api = newFakeApi()
	end)

	after_each(function()
		os.execute('rm -rf "' .. tmpDir .. '"')
	end)

	it("loads without writing anything and makes no requests while nothing is tracked", function()
		local manager = newManager()
		assert.is_nil(manager.broken)
		for _ = 1, 10 do
			advance(600)
			manager:OnFrame()
		end
		assert.are.equals(0, #api.requests)
		assert.are.equals(0, #madeDirs)
		assert.is_nil(readFile(tmpDir .. "LiveSync/settings.json"))
		assert.are.equals("pob", manager.settings.clientId)
		assert.are.equals(300, manager.settings.pollIntervalSec)
	end)

	it("survives a missing or corrupt settings file and an unusable user path", function()
		os.execute('mkdir -p "' .. tmpDir .. 'LiveSync"')
		local file = io.open(tmpDir .. "LiveSync/settings.json", "wb")
		file:write("{ this is not json")
		file:close()
		local manager = newManager()
		assert.is_nil(manager.broken)
		assert.are.equals("pob", manager.settings.clientId)
		assert.are.same({ }, manager.settings.characters)
		assert.are.equals("{ this is not json", readFile(tmpDir .. "LiveSync/settings.json"))

		local noPath = Manager.new({ tree = main.tree }, { api = api, now = clock, makeDir = makeDir, sleepGap = math.huge })
		noPath:OnFrame()
		assert.are.equals(0, #madeDirs)
		assert.are.equals("disabled", noPath:Status(CHAR_KEY).state)
	end)

	it("persists settings and reloads them", function()
		local manager = newManager()
		assert.are.equals(60, manager:SetPollInterval(10))
		assert.are.equals(120, manager:SetPollInterval(120))
		manager:Track({ realm = "poe2", league = "Standard", name = "Tester" }, "/builds/Live - Tester.xml")
		assert.are.same({ tmpDir .. "LiveSync/", tmpDir .. "LiveSync/characters/" }, madeDirs)

		local reloaded = newManager()
		assert.are.equals(120, reloaded.settings.pollIntervalSec)
		local entry = reloaded.settings.characters[CHAR_KEY]
		assert.is_not_nil(entry)
		assert.are.equals("Tester", entry.name)
		assert.are.equals("Standard", entry.league)
		assert.are.equals("poe2", entry.realm)
		assert.are.equals("/builds/Live - Tester.xml", entry.buildFile)

		reloaded:Untrack(CHAR_KEY)
		assert.are.same({ }, newManager().settings.characters)
	end)

	it("polls on schedule: first poll shortly after start, then every interval", function()
		local manager = newManager()
		manager:Track({ name = "Tester", league = "Standard" })
		manager:OnFrame()
		assert.are.equals(0, #api.requests)
		advance(5)
		manager:OnFrame()
		assert.are.equals(1, #api.requests)
		assert.are.equals("poe2", lastRequest().realm)
		assert.are.equals("Tester", lastRequest().name)
		assert.are.equals("fetching", manager:Status(CHAR_KEY).state)

		respond(charBody())
		local status = manager:Status(CHAR_KEY)
		assert.are.equals("idle", status.state)
		assert.are.equals(clockNow + 300, status.nextPoll)
		assert.are.equals(clockNow, status.lastChecked)

		advance(299)
		manager:OnFrame()
		assert.are.equals(1, #api.requests)
		advance(1)
		manager:OnFrame()
		assert.are.equals(2, #api.requests)
	end)

	it("starts from the stored lastChecked after a restart", function()
		local manager = newManager()
		manager:Track({ name = "Tester", league = "Standard" })
		advance(5)
		manager:OnFrame()
		respond(charBody())
		local checkedAt = clockNow

		advance(100)
		local restarted = newManager()
		restarted:OnFrame()
		assert.are.equals(1, #api.requests)
		assert.are.equals(checkedAt + 300, restarted:Status(CHAR_KEY).nextPoll)
		advance(200)
		restarted:OnFrame()
		assert.are.equals(2, #api.requests)
	end)

	it("keeps at most one request in flight", function()
		local manager = newManager()
		manager:Track({ name = "Tester", league = "Standard" })
		manager:Track({ name = "Other", league = "Standard" })
		advance(5)
		manager:OnFrame()
		manager:OnFrame()
		advance(60)
		manager:OnFrame()
		assert.are.equals(1, #api.requests)
		local first = lastRequest().name
		respond(charBody({ name = first }))
		manager:OnFrame()
		assert.are.equals(2, #api.requests)
		assert.are_not.equals(first, lastRequest().name)
	end)

	it("drops a request that never answers", function()
		local manager = newManager()
		manager:Track({ name = "Tester", league = "Standard" })
		advance(5)
		manager:OnFrame()
		assert.are.equals(1, #api.requests)
		advance(179)
		manager:OnFrame()
		assert.are.equals(1, #api.requests)
		advance(1)
		manager:OnFrame()
		local status = manager:Status(CHAR_KEY)
		assert.are.equals("backoff", status.state)
		assert.are.equals(clockNow + 300, status.nextPoll)
		-- A late answer is ignored
		api.requests[1].callback(charBody(), nil)
		assert.are.equals(0, #manager:GetStore(CHAR_KEY):List())
	end)

	it("waits for the rate limiter's next allowed time on 429 and backs off", function()
		local manager = newManager()
		manager:Track({ name = "Tester", league = "Standard" })
		advance(5)
		manager:OnFrame()
		respond(clockNow + 1000, "Response code: 429")
		local status = manager:Status(CHAR_KEY)
		assert.are.equals("waiting", status.state)
		assert.are.equals(clockNow + 1000, status.nextPoll)

		advance(1000)
		manager:OnFrame()
		assert.are.equals(2, #api.requests)
		-- A limiter time sooner than the backoff: the backoff wins, and doubles
		respond(clockNow + 10, "Response code: 429")
		assert.are.equals(clockNow + 600, manager:Status(CHAR_KEY).nextPoll)

		advance(600)
		manager:OnFrame()
		respond(charBody())
		assert.are.equals("idle", manager:Status(CHAR_KEY).state)
		assert.are.equals(clockNow + 300, manager:Status(CHAR_KEY).nextPoll)
	end)

	it("asks the rate limiter before sending a request", function()
		local limiterTime = START + 50
		api.rateLimiter = {
			NextRequestTime = function(_, policy, now)
				assert.are.equals("character-request-limit-poe2", policy)
				return limiterTime
			end,
		}
		local manager = newManager()
		manager:Track({ name = "Tester", league = "Standard" })
		advance(5)
		manager:OnFrame()
		assert.are.equals(0, #api.requests)
		assert.are.equals("waiting", manager:Status(CHAR_KEY).state)
		assert.are.equals(START + 50, manager:Status(CHAR_KEY).nextPoll)
		-- Another request on the policy is in flight: the limiter answers far in the future
		limiterTime = 1956528000
		advance(45)
		manager:OnFrame()
		assert.are.equals(0, #api.requests)
		assert.are.equals(clockNow + 5, manager:Status(CHAR_KEY).nextPoll)
		limiterTime = 0
		advance(5)
		manager:OnFrame()
		assert.are.equals(1, #api.requests)
	end)

	it("backs off exponentially on repeated errors, capped at an hour", function()
		local manager = newManager()
		manager:Track({ name = "Tester", league = "Standard" })
		advance(5)
		local expected = { 300, 600, 1200, 2400, 3600, 3600 }
		for index, delay in ipairs(expected) do
			manager:OnFrame()
			assert.are.equals(index, #api.requests)
			if index % 2 == 0 then
				respond("false", nil)
			else
				respond("", "Response code: 503")
			end
			local status = manager:Status(CHAR_KEY)
			assert.are.equals("backoff", status.state)
			assert.are.equals(clockNow + delay, status.nextPoll)
			assert.is_not_nil(status.lastError)
			advance(delay)
		end
		manager:OnFrame()
		respond("{ not json", nil)
		assert.are.equals(clockNow + 3600, manager:Status(CHAR_KEY).nextPoll)
	end)

	it("stops polling after repeated client errors until SyncNow, and shows the API message", function()
		local notFound = '{"error":{"code":1,"message":"Resource not found"}}'
		local manager = newManager()
		manager:Track({ name = "Tester", league = "Standard" })
		advance(5)
		manager:OnFrame()
		respond(notFound, "Response code: 404")
		local status = manager:Status(CHAR_KEY)
		assert.are.equals("backoff", status.state)
		assert.matches("Resource not found", status.lastError)
		advance(300)
		manager:OnFrame()
		respond(notFound, "Response code: 404")
		advance(600)
		manager:OnFrame()
		respond('{"error":{"code":6,"message":"Forbidden"}}', "Response code: 403")
		status = manager:Status(CHAR_KEY)
		assert.are.equals("error", status.state)
		assert.matches("Forbidden", status.lastError)
		assert.are.equals(3, #api.requests)

		advance(100000)
		manager:OnFrame()
		assert.are.equals(3, #api.requests)
		-- Survives a restart
		local restarted = newManager()
		restarted:OnFrame()
		assert.are.equals("error", restarted:Status(CHAR_KEY).state)
		assert.are.equals(3, #api.requests)

		restarted:SyncNow(CHAR_KEY)
		restarted:OnFrame()
		assert.are.equals(4, #api.requests)
		-- One more client error stops it again
		respond(notFound, "Response code: 404")
		assert.are.equals("error", restarted:Status(CHAR_KEY).state)
		advance(100000)
		restarted:OnFrame()
		assert.are.equals(4, #api.requests)
	end)

	it("goes to noauth without a token and resumes when one appears", function()
		local manager = newManager()
		manager:Track({ name = "Tester", league = "Standard" })
		advance(5)
		manager:OnFrame()
		assert.are.equals(1, #api.requests)
		-- PoEAPI clears its tokens before answering ERROR_NO_AUTH
		api.authToken = nil
		respond(nil, api.ERROR_NO_AUTH)
		assert.are.equals("noauth", manager:Status(CHAR_KEY).state)
		for _ = 1, 5 do
			advance(600)
			manager:OnFrame()
		end
		assert.are.equals(1, #api.requests)
		assert.are.equals("noauth", manager:Status(CHAR_KEY).state)

		api.authToken = "token-2"
		manager:OnFrame()
		assert.are.equals(2, #api.requests)
		respond(charBody())
		assert.are.equals("idle", manager:Status(CHAR_KEY).state)
	end)

	it("persists tokens that were refreshed during a request", function()
		local manager = newManager()
		manager:Track({ name = "Tester", league = "Standard" })
		advance(5)
		manager:OnFrame()
		-- The refresh token rotates while the request is made
		api.authToken = "token-2"
		api.refreshToken = "refresh-2"
		respond(charBody())
		assert.are.equals(1, api.updateMainCalls)
		assert.are.equals("token-2", fakeMain.lastToken)
		assert.are.equals("refresh-2", fakeMain.lastRefreshToken)

		advance(300)
		manager:OnFrame()
		respond(charBody())
		assert.are.equals(1, api.updateMainCalls)

		-- Error answers too
		advance(300)
		manager:OnFrame()
		api.authToken = "token-3"
		respond("", "Response code: 503")
		assert.are.equals(2, api.updateMainCalls)
		assert.are.equals("token-3", fakeMain.lastToken)
	end)

	it("stores nothing when the character only changed volatile data", function()
		local manager = newManager()
		manager:Track({ name = "Tester", league = "Standard" })
		assert.are.equals("changed", manager:HandleResponse(CHAR_KEY, charBody({ experience = 1000 })))
		local store = manager:GetStore(CHAR_KEY)
		assert.are.equals(1, #store:List())

		advance(300)
		assert.are.equals("unchanged", manager:HandleResponse(CHAR_KEY, charBody({ experience = 5000 })))
		assert.are.equals(1, #store:List())
		assert.are.equals(clockNow, store.index.meta.lastChecked)
		assert.are.equals(START, manager:Status(CHAR_KEY).lastChange)
	end)

	it("stores a pending snapshot with a summary when the character changed", function()
		local manager = newManager()
		manager:Track({ name = "Tester", league = "Standard" })
		assert.are.equals("changed", manager:HandleResponse(CHAR_KEY, charBody({ level = 10 })))
		advance(300)
		assert.are.equals("changed", manager:HandleResponse(CHAR_KEY, charBody({ level = 11, league = "Rise of the Abyssal" })))

		local store = manager:GetStore(CHAR_KEY)
		local list = store:List()
		assert.are.equals(2, #list)
		local latest = list[1]
		assert.True(latest.pending)
		assert.are.equals(11, latest.level)
		assert.are.equals(clockNow, latest.time)
		assert.is_table(latest.summary)
		assert.is_string(latest.summary.headline)
		assert.matches("11", latest.summary.headline)
		assert.are.equals(2, #store:Pending())

		-- The raw API answer is kept for the import
		local stored = dkjson.decode(store:LoadCharJSON(latest.id))
		assert.are.equals(11, (stored.character or stored).level)

		local status = manager:Status(CHAR_KEY)
		assert.are.equals(2, status.pendingCount)
		assert.are.equals(2, status.snapshotCount)
		assert.are.equals(clockNow, status.lastChange)

		-- The link follows the character's league
		assert.are.equals("Rise of the Abyssal", newManager().settings.characters[CHAR_KEY].league)

		local diff = manager:DiffSnapshots(CHAR_KEY, list[2].id, list[1].id)
		assert.is_string(diff.headline)
		assert.is_table(diff.lines)
	end)

	it("drops the limiter's busy placeholder from the character list's retry time", function()
		local manager = newManager()
		local results = { }
		local function fetch()
			manager:FetchCharacterList(function(list, err, retryAt)
				table.insert(results, { list = list, err = err, retryAt = retryAt })
			end)
		end
		fetch()
		api.listCallback(1956528000, "Response code: 429")
		assert.are.equals("ratelimited", results[1].err)
		assert.is_nil(results[1].retryAt)
		fetch()
		api.listCallback(clockNow + 30, "Response code: 429")
		assert.are.equals(clockNow + 30, results[2].retryAt)
		fetch()
		api.listCallback('{"characters":[{"name":"Tester","league":"Standard","class":"Witch","level":10}]}')
		assert.are.equals("Tester", results[3].list[1].name)
		assert.are.equals("poe2", results[3].list[1].realm)
	end)

	it("saves tokens refreshed elsewhere on the next frame", function()
		local manager = newManager()
		manager:OnFrame()
		assert.are.equals(0, api.updateMainCalls)
		-- e.g. ImportTab's own download refreshed the token
		api.authToken = "token-elsewhere"
		api.refreshToken = "refresh-elsewhere"
		manager:OnFrame()
		assert.are.equals(1, api.updateMainCalls)
		assert.are.equals("token-elsewhere", fakeMain.lastToken)
		assert.are.equals("refresh-elsewhere", fakeMain.lastRefreshToken)
		manager:OnFrame()
		assert.are.equals(1, api.updateMainCalls)
	end)

	it("waits a moment after the computer slept", function()
		local manager = newManager({ sleepGap = 60 })
		manager:Track({ name = "Tester", league = "Standard" })
		advance(5)
		manager:OnFrame()
		respond(charBody())
		assert.are.equals(clockNow + 300, manager:Status(CHAR_KEY).nextPoll)
		-- Asleep for longer than the interval
		advance(1000)
		manager:OnFrame()
		assert.are.equals(1, #api.requests)
		assert.are.equals(clockNow + 30, manager:Status(CHAR_KEY).nextPoll)
		advance(29)
		manager:OnFrame()
		assert.are.equals(1, #api.requests)
		advance(1)
		manager:OnFrame()
		assert.are.equals(2, #api.requests)
	end)

	describe("refreshing the login", function()
		local TOKEN_URL = "https://www.pathofexile.com/oauth/token"
		local GOOD_ANSWER = '{"access_token":"token-2","refresh_token":"refresh-2","expires_in":36000}'
		local originalDownloadPage, posts

		local function answerWith(response, errMsg)
			launch.DownloadPage = function(_, url, callback, params)
				table.insert(posts, { url = url, params = params, callback = callback })
				if response ~= nil or errMsg ~= nil then
					callback(response, errMsg)
				end
			end
		end

		before_each(function()
			originalDownloadPage = launch.DownloadPage
			posts = { }
			-- Expires within the refresh margin
			api.tokenExpiry = os.time() + 30
		end)

		after_each(function()
			launch.DownloadPage = originalDownloadPage
		end)

		it("refreshes an expiring token before polling and keeps the login on network errors", function()
			answerWith(nil, "Couldn't resolve host name")
			local manager = newManager()
			manager:Track({ name = "Tester", league = "Standard" })
			advance(5)
			manager:OnFrame()
			assert.are.equals(1, #posts)
			assert.are.equals(TOKEN_URL, posts[1].url)
			assert.are.equals("client_id=pob&grant_type=refresh_token&refresh_token=refresh-1", posts[1].params.body)
			assert.are.equals(0, #api.requests)
			assert.are.equals("token-1", api.authToken)
			assert.are.equals("refresh-1", api.refreshToken)
			assert.are.equals(0, api.resetCalls)
			local status = manager:Status(CHAR_KEY)
			assert.are.equals("waiting", status.state)
			assert.matches("Couldn't refresh the login %(network%): Couldn't resolve host name", status.lastError)
			assert.are.equals(clockNow + 300, status.nextPoll)

			-- Not retried every frame
			advance(299)
			manager:OnFrame()
			assert.are.equals(1, #posts)
			advance(1)
			manager:OnFrame()
			assert.are.equals(2, #posts)
			assert.are.equals(clockNow + 600, manager:Status(CHAR_KEY).nextPoll)

			-- The network is back
			answerWith({ header = "HTTP/1.1 200 OK\r\n", body = GOOD_ANSWER })
			advance(600)
			manager:OnFrame()
			assert.are.equals(3, #posts)
			assert.are.equals("token-2", api.authToken)
			assert.are.equals("refresh-2", api.refreshToken)
			assert.True(api.tokenExpiry >= os.time() + 36000 - 5)
			-- Saved at once: the old refresh token is dead now
			assert.are.equals("token-2", fakeMain.lastToken)
			assert.are.equals("refresh-2", fakeMain.lastRefreshToken)
			assert.are.equals(0, #api.requests)
			manager:OnFrame()
			assert.are.equals(1, #api.requests)
			assert.are.equals(3, #posts)
		end)

		it("treats a garbled refresh answer as a network error", function()
			answerWith({ header = "HTTP/1.1 200 OK\r\n", body = "<html>maintenance</html>" })
			local manager = newManager()
			manager:Track({ name = "Tester", league = "Standard" })
			advance(5)
			manager:OnFrame()
			assert.are.equals("token-1", api.authToken)
			assert.are.equals(0, api.resetCalls)
			assert.matches("Couldn't refresh the login", manager:Status(CHAR_KEY).lastError)
			answerWith({ header = "HTTP/1.1 200 OK\r\n", body = '{"token_type":"bearer"}' })
			advance(300)
			manager:OnFrame()
			assert.are.equals(2, #posts)
			assert.are.equals("token-1", api.authToken)
			assert.are.equals("waiting", manager:Status(CHAR_KEY).state)
		end)

		it("signs out when the server rejects the refresh token", function()
			answerWith(nil, "Response code: 400")
			local manager = newManager()
			manager:Track({ name = "Tester", league = "Standard" })
			advance(5)
			manager:OnFrame()
			assert.are.equals(1, api.resetCalls)
			assert.is_nil(api.authToken)
			assert.are.equals("noauth", manager:Status(CHAR_KEY).state)
			advance(600)
			manager:OnFrame()
			assert.are.equals(1, #posts)
			assert.are.equals(0, #api.requests)
		end)

		it("keeps tokens another refresh rotated meanwhile when its own refresh is rejected", function()
			answerWith()
			local manager = newManager()
			manager:Track({ name = "Tester", league = "Standard" })
			advance(5)
			manager:OnFrame()
			assert.are.equals(1, #posts)
			-- ImportTab refreshed in the meantime with the same refresh token, and won
			api.authToken = "token-import"
			api.refreshToken = "refresh-import"
			api.tokenExpiry = os.time() + 36000
			posts[1].callback(nil, "Response code: 400")
			assert.are.equals(0, api.resetCalls)
			assert.are.equals("token-import", api.authToken)
			manager:OnFrame()
			assert.are.equals("token-import", fakeMain.lastToken)
			assert.are.equals(1, #api.requests)
		end)

		it("refreshes once at a time and doesn't poll while refreshing", function()
			answerWith()
			local manager = newManager()
			manager:Track({ name = "Tester", league = "Standard" })
			manager:Track({ name = "Other", league = "Standard" })
			advance(5)
			for _ = 1, 5 do
				manager:OnFrame()
				advance(10)
			end
			assert.are.equals(1, #posts)
			assert.are.equals(0, #api.requests)
			assert.are.equals("token-1", api.authToken)

			posts[1].callback({ header = "HTTP/1.1 200 OK\r\n", body = GOOD_ANSWER })
			assert.are.equals("token-2", api.authToken)
			assert.are.equals("token-2", fakeMain.lastToken)
			manager:OnFrame()
			assert.are.equals(1, #api.requests)
			assert.are.equals(1, #posts)
			respond(charBody({ name = lastRequest().name }))
			manager:OnFrame()
			assert.are.equals(2, #api.requests)
			assert.are.equals(1, #posts)
		end)

		it("gives up on a refresh that never answers", function()
			answerWith()
			local manager = newManager()
			manager:Track({ name = "Tester", league = "Standard" })
			advance(5)
			manager:OnFrame()
			advance(180)
			manager:OnFrame()
			assert.are.equals("waiting", manager:Status(CHAR_KEY).state)
			assert.matches("timed out", manager:Status(CHAR_KEY).lastError)
			-- A late answer is ignored
			posts[1].callback({ header = "HTTP/1.1 200 OK\r\n", body = GOOD_ANSWER })
			assert.are.equals("token-1", api.authToken)
			-- SyncNow tries again at once
			manager:SyncNow(CHAR_KEY)
			manager:OnFrame()
			assert.are.equals(2, #posts)
		end)
	end)

	describe("with the real PoEAPI", function()
		local originalDownloadPage, originalSaveSettings, originalTokens, hadResponseFile

		before_each(function()
			originalDownloadPage = launch.DownloadPage
			originalSaveSettings = main.SaveSettings
			originalTokens = { main.lastToken, main.lastRefreshToken, main.tokenExpiry }
			main.SaveSettings = function() end
			local file = io.open("poe_api_response.json", "r")
			hadResponseFile = file ~= nil
			if file then
				file:close()
			end
		end)

		after_each(function()
			launch.DownloadPage = originalDownloadPage
			main.SaveSettings = originalSaveSettings
			main.lastToken, main.lastRefreshToken, main.tokenExpiry = originalTokens[1], originalTokens[2], originalTokens[3]
			if not hadResponseFile then
				os.remove("poe_api_response.json")
			end
		end)

		it("logs out only when the client id changes, and refreshes tokens with that client id", function()
			local realApi = new("PoEAPI"):PoEAPI("access-1", "refresh-1", os.time() + 3600)
			local manager = newManager({ main = main, api = realApi })
			assert.are.equals("pob", realApi.clientId)

			assert.False(manager:SetClientId("pob"))
			assert.are.equals("access-1", realApi.authToken)
			assert.True(manager:SetClientId("  my-client "))
			assert.are.equals("my-client", manager.settings.clientId)
			assert.are.equals("my-client", realApi.clientId)
			assert.is_nil(realApi.authToken)
			assert.is_nil(realApi.refreshToken)
			assert.are.equals("my-client", newManager().settings.clientId)

			-- Signed in again with the new client; the access token has expired
			realApi.authToken = "access-1"
			realApi.refreshToken = "refresh-1"
			realApi.tokenExpiry = os.time() - 60
			main.lastToken = "access-1"
			local calls = { }
			launch.DownloadPage = function(_, url, callback, params)
				table.insert(calls, { url = url, params = params })
				if url == "https://www.pathofexile.com/oauth/token" then
					callback({ header = "HTTP/1.1 200 OK\r\n", body = '{"access_token":"access-2","refresh_token":"refresh-2","expires_in":36000}' })
				else
					callback({ header = "HTTP/1.1 200 OK\r\n", body = charBody() })
				end
			end

			manager:Track({ name = "Tester", league = "Standard" })
			advance(5)
			-- The manager refreshes the expired token itself, then polls on the next frame
			manager:OnFrame()
			assert.are.equals(1, #calls)
			manager:OnFrame()

			assert.are.equals(2, #calls)
			assert.are.equals("https://www.pathofexile.com/oauth/token", calls[1].url)
			assert.matches("^client_id=my%-client&grant_type=refresh_token&refresh_token=refresh%-1$", calls[1].params.body)
			assert.are.equals("https://api.pathofexile.com/character/poe2/Tester", calls[2].url)
			assert.are.equals("Authorization: Bearer access-2", calls[2].params.header)
			-- The rotated tokens were saved for the next start
			assert.are.equals("access-2", main.lastToken)
			assert.are.equals("refresh-2", main.lastRefreshToken)
			assert.are.equals("idle", manager:Status(CHAR_KEY).state)
			assert.are.equals(1, #manager:GetStore(CHAR_KEY):List())
		end)

		it("uses the client id in the authorize URL and the token exchange", function()
			local originalLaunchSubScript = _G.LaunchSubScript
			local originalSubScripts = launch.subScripts
			launch.subScripts = { }
			local authUrl, tokenBody
			_G.LaunchSubScript = function(_, _, _, url)
				authUrl = url
				return 321
			end
			launch.DownloadPage = function(_, url, callback, params)
				tokenBody = params.body
				callback({ header = "HTTP/1.1 200 OK\r\n", body = '{"access_token":"a","refresh_token":"r","expires_in":36000}' })
			end
			local realApi = new("PoEAPI"):PoEAPI()
			local manager = newManager({ main = main, api = realApi })
			manager:SetClientId("my-client")
			local loginResult
			local ok, err = pcall(function()
				manager:Login(function(success) loginResult = success end)
				launch.subScripts[321].callback("code", nil, authUrl:match("state=([^&]+)"), 4321)
			end)
			_G.LaunchSubScript = originalLaunchSubScript
			launch.subScripts = originalSubScripts
			assert.True(ok, err)
			assert.matches("authorize%?client_id=my%-client&response_type=code", authUrl)
			assert.matches("^client_id=my%-client&grant_type=authorization_code", tokenBody)
			assert.True(loginResult)
			assert.are.equals("a", main.lastToken)
		end)
	end)
end)
