-- PostfixAdmin SQL Authentication module for Prosody IM
-- Copyright (C) 2011 Tomasz Sterna <tomek@xiaoka.com>
-- Copyright (C) 2011 Waqas Hussain <waqas20@gmail.com>
-- Copyright (C) 2026 Travis Burtrum <admin@moparisthebest.com>
--

local new_sasl = require "util.sasl".new;
local DBI = require "DBI"

local connection;
local params = module:get_option("auth_postfixadmin", module:get_option("auth_sql", module:get_option("sql")));
-- Values accepted by PostgreSQL's gen_salt(); MySQL only supports bf.
local password_hash_algos = {
	des = true, xdes = true, md5 = true, bf = true,
	sha256crypt = true, sha512crypt = true,
};
local password_hash_algo = module:get_option("auth_postfixadmin_password_hash", module:get_option("auth_sql_password_hash", "bf"));
local default_iteration_count = module:get_option_integer("default_iteration_count", 10000, 4096);
-- SCRAM cannot be used until an account has scram_secrets. Some clients
-- (e.g. Gajim) select SCRAM and never fall back to PLAIN, so advertisement
-- must be disabled until every account has logged in once.
local advertise_scram = module:get_option_boolean("auth_postfixadmin_advertise_scram", false);

local usermanager = require "core.usermanager";

local json = require "util.json";
local hex = require "util.hex";
local to_hex, from_hex = hex.encode, hex.decode;
local saslprep = require "util.encodings".stringprep.saslprep;
local secure_equals = require "util.hashes".equals;
local random = require "util.random";

local scram_hashers = require "util.sasl.scram".hashers;

local function test_connection()
	if not connection then return nil; end
	if connection:ping() then
		return true;
	else
		module:log("debug", "Database connection closed");
		connection = nil;
	end
end
local function connect()
	if not test_connection() then
		prosody.unlock_globals();
		local dbh, err = DBI.Connect(
			params.driver, params.database,
			params.username, params.password,
			params.host, params.port
		);
		prosody.lock_globals();
		if not dbh then
			module:log("debug", "Database connection failed: %s", tostring(err));
			return nil, err;
		end
		module:log("debug", "Successfully connected to database");
		dbh:autocommit(true); -- don't run in transaction
		connection = dbh;
		return connection;
	end
end

do -- process options to get a db connection
	assert(params and (params.driver == "PostgreSQL" or params.driver == "MySQL"),
		"auth_postfixadmin only supports PostgreSQL or MySQL");
	assert(params.database, "Both the SQL driver and the database need to be specified");
	if params.driver == "MySQL" then
		assert(password_hash_algo == "bf", "auth_postfixadmin: MySQL only supports bcrypt (bf)");
	else
		assert(password_hash_algos[password_hash_algo],
			"auth_postfixadmin: auth_postfixadmin_password_hash must be des, xdes, md5, bf, sha256crypt or sha512crypt");
	end
	assert(connect());
end

local function getsql(sql, ...)
	if params.driver == "PostgreSQL" then
		sql = sql:gsub("`", "\"");
	end
	if not test_connection() then connect(); end
	-- do prepared statement stuff
	local stmt, err = connection:prepare(sql);
	if not stmt and not test_connection() then error("connection failed"); end
	if not stmt then module:log("error", "QUERY FAILED: %s %s", err, debug.traceback()); return nil, err; end
	-- run query
	local ok, err = stmt:execute(...);
	if not ok and not test_connection() then error("connection failed"); end
	if not ok then return nil, err; end
	
	return stmt;
end

local function check_user(username)
	local stmt, err = getsql("SELECT `local_part` FROM `mailbox` WHERE `active` = '1' AND xmpp_active = '1' AND `local_part`=? AND `domain`=?", username, module.host);
	if stmt then
		for row in stmt:rows(true) do
			return true;
		end
	end
end

-- Unlike check_user(), this ignores `active`/`xmpp_active`: user_exists()
-- must report whether the mailbox exists at all, while is_enabled() reports
-- whether it may log in.
local function account_exists(username)
	local stmt, err = getsql("SELECT `local_part` FROM `mailbox` WHERE `local_part`=? AND `domain`=?", username, module.host);
	if stmt then
		for row in stmt:rows(true) do
			return true;
		end
	end
end

local function get_account_info(username)
	local stmt, err;
	if params.driver == "MySQL" then
		stmt, err = getsql("SELECT UNIX_TIMESTAMP(`created`) AS created, UNIX_TIMESTAMP(`modified`) AS modified, (`active` = '1' AND `xmpp_active` = '1') AS enabled FROM `mailbox` WHERE `local_part`=? AND `domain`=?", username, module.host);
	else
		stmt, err = getsql("SELECT EXTRACT(EPOCH FROM `created`)::bigint AS created, EXTRACT(EPOCH FROM `modified`)::bigint AS modified, (`active` = '1' AND `xmpp_active` = '1') AS enabled FROM `mailbox` WHERE `local_part`=? AND `domain`=?", username, module.host);
	end
	if not stmt then
		return nil, tostring(err);
	end
	for row in stmt:rows(true) do
		return {
			created = tonumber(row.created);
			-- `modified` changes on any PostfixAdmin edit, not only on a
			-- password change, but it is the only existing column available.
			password_updated = tonumber(row.modified);
			enabled = row.enabled == true or row.enabled == 1 or row.enabled == "1" or row.enabled == "t";
		};
	end
	return nil, "Account not available";
end

local function check_password(username, password)
	-- Single query: always returns one row (dummy for unknown users) so timing stays similar.
	local dummy = "$2a$06$" .. string.rep("0", 53);
	-- Build query with CAST for MySQL to avoid NUL-padded binary results from DBI.
	local sql;
	if params.driver == "MySQL" then
		sql = "SELECT CAST(COALESCE(m.password, ?) AS CHAR) AS password, CAST(ENCRYPT(?, COALESCE(m.password, ?)) AS CHAR) AS computed FROM (SELECT 1) AS t LEFT JOIN mailbox m ON m.local_part=? AND m.domain=? AND m.active='1' AND m.xmpp_active = '1'";
	else
		sql = "SELECT COALESCE(m.password, ?) AS password, CRYPT(?, COALESCE(m.password, ?)) AS computed FROM (SELECT 1) AS t LEFT JOIN mailbox m ON m.local_part=? AND m.domain=? AND m.active='1' AND m.xmpp_active = '1'";
	end
	local stmt, err = getsql(sql, dummy, password, dummy, username, module.host);
	local stored, computed;
	if stmt then
		for row in stmt:rows(true) do
			stored = row.password;
			computed = row.computed;
			break;
		end
	end
	if not computed then
		return false;
	end
	-- Never authenticate against the dummy hash.
	return secure_equals(computed, stored) and stored ~= dummy;
end

local function get_scram_secrets(username)
	local stmt, err = getsql("SELECT scram_secrets FROM mailbox WHERE active = '1' AND xmpp_active = '1' AND local_part=? AND domain=?", username, module.host);
	if stmt then
		for row in stmt:rows(true) do
			local raw = row.scram_secrets;
			if raw and raw ~= "" and raw ~= json.null then
				local ok, data = pcall(json.decode, raw);
				if ok and type(data) == "table" then
					return data;
				end
			end
		end
	end
	return nil;
end

local function make_scram_secrets(password)
	local secrets = {};
	local prepared = saslprep(password);
	if not prepared then return nil; end
	for hash_name, hasher in pairs(scram_hashers) do
		if type(hasher) == "function" then
			local salt = to_hex(random.bytes(16));
			local iteration_count = default_iteration_count;
			local ok, stored_key, server_key = hasher(prepared, salt, iteration_count);
			if ok then
				secrets[hash_name] = {
					salt = salt;
					iteration_count = iteration_count;
					stored_key = to_hex(stored_key);
					server_key = to_hex(server_key);
				};
			end
		end
	end
	if next(secrets) then
		return json.encode(secrets);
	end
end

local function write_scram_secrets(username, password)
	local encoded = make_scram_secrets(password);
	if not encoded then return; end
	local stmt, err = getsql("UPDATE mailbox SET scram_secrets=? WHERE local_part=? AND domain=?", encoded, username, module.host);
	if not stmt then
		module:log("error", "Failed to write scram secrets: %s", tostring(err));
	end
end

provider = {};

function provider.test_password(username, password)
	local ok = password and check_password(username, password);
	if ok then
		-- On successful plain auth, (re)generate scram secrets for all supported algos.
		pcall(write_scram_secrets, username, password);
	end
	return ok;
end
function provider.get_password(username)
	return nil, "Getting password is not supported.";
end
function provider.set_password(username, password)
	password = saslprep(password);
	if not password then
		return nil, "Password fails SASLprep.";
	end
	if not account_exists(username) then
		return nil, "User not found.";
	end
	local scram_secrets = make_scram_secrets(password);
	if not scram_secrets then
		return nil, "Failed to generate SCRAM secrets.";
	end
	local stmt, err;
	if params.driver == "PostgreSQL" then
		stmt, err = getsql("UPDATE mailbox SET password = CRYPT(?, gen_salt(?)), scram_secrets=?, modified = now() WHERE local_part=? AND domain=?",
			password, password_hash_algo, scram_secrets, username, module.host);
	else -- MySQL, guaranteed by the startup check
		-- MySQL has no gen_salt(); ENCRYPT(str) without a salt defaults to weak DES,
		-- so generate a bcrypt salt here and pass it to ENCRYPT().
		local chars = "./ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
		local rnd = random.bytes(22);
		local salt = "$2a$06$";
		for i = 1, 22 do
			local byte = rnd:byte(i);
			salt = salt .. chars:sub((byte % 64) + 1, (byte % 64) + 1);
		end
		stmt, err = getsql("UPDATE mailbox SET password = ENCRYPT(?, ?), scram_secrets=?, modified = CURRENT_TIMESTAMP WHERE local_part=? AND domain=?",
			password, salt, scram_secrets, username, module.host);
	end
	if not stmt then
		return nil, tostring(err);
	end
	return true;
end
function provider.get_account_info(username)
	return get_account_info(username);
end
function provider.user_exists(username)
	return account_exists(username) and true;
end
function provider.is_enabled(username)
	return check_user(username) and true or false;
end
function provider.create_user(username, password)
	return nil, "Account creation/modification not supported.";
end

local function hashprep(name)
	return name:lower():gsub("-", "_");
end

function provider.get_sasl_handler()
	local testpass_authentication_profile = {
		plain_test = function(sasl, username, password, realm)
			local r = usermanager.test_password(username, realm, password);
			return r, true;
		end,
	};
	-- Add scram profiles for all supported algos, reading secrets from DB.
	if advertise_scram then
		for hash_name, hasher in pairs(scram_hashers) do
			local profile_name = "scram_" .. hashprep(hash_name);
			testpass_authentication_profile[profile_name] = function(self, username, realm, authzid)
				local secrets = get_scram_secrets(username);
				if not secrets then return nil; end
				local data = secrets[hash_name];
				if type(data) ~= "table" then return nil; end
				local stored_key = data.stored_key and from_hex(data.stored_key);
				local server_key = data.server_key and from_hex(data.server_key);
				local iteration_count = data.iteration_count;
				local salt = data.salt;
				if not (stored_key and server_key and iteration_count and salt) then
					return nil;
				end
				return stored_key, server_key, iteration_count, salt, true;
			end;
		end
	end
	return new_sasl(module.host, testpass_authentication_profile);
end

function provider.users()
	local stmt, err = getsql("SELECT `local_part` FROM `mailbox` WHERE `active` = '1' AND xmpp_active = '1' AND `domain`=?", module.host);
	if stmt then
		local next, state = stmt:rows(true)
		return function()
			for row in next, state do
				return row.local_part;
			end
		end
	end
	return stmt, err;
end

module:provides("auth", provider);
