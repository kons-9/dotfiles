-- Headless test suite for os-wrapper.nvim
local passed, failed = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print("PASS: " .. name)
    else
        failed = failed + 1
        print("FAIL: " .. name .. " -> " .. tostring(err))
    end
end

test("core/path works without vim.*", function()
    local saved_vim = _G.vim
    _G.vim = nil
    local ok, err = pcall(function()
        local p = dofile("lua/os_wrapper/core/path.lua")
        assert(p.normalize("C:\\Users\\foo\\\\bar\\") == "C:/Users/foo/bar")
        assert(p.normalize("C:\\") == "C:/")
        assert(p.key("C:\\Users\\Foo", true) == "c:/users/foo")
        assert(p.key("/Tmp/Foo", false) == "/Tmp/Foo")
        assert(p.is_abs("C:\\foo") == true)
        assert(p.is_abs("/tmp/foo") == true)
        assert(p.is_abs("rel/path") == false)
        assert(p.join("C:/a", "b/", "c.lua") == "C:/a/b/c.lua")
        assert(p.dirname("C:/a/b/c.lua") == "C:/a/b")
        assert(p.basename("C:/a/b/c.lua") == "c.lua")
        assert(p.strip_crlf("a\r\nb\r") == "a\nb")
        assert(p.shorten_home("C:/Users/me/dev", "C:/Users/me", true) == "~/dev")
    end)
    _G.vim = saved_vim
    assert(ok, err)
end)

test("fs read/write/json/copy/unlink roundtrip", function()
    local os_w = require("os_wrapper")
    local base = os_w.path.join(vim.fn.tempname() .. "_os_wrapper_test")
    local f1 = os_w.path.join(base, "sub", "data.json")
    local f2 = os_w.path.join(base, "copy.json")

    local ok, err = os_w.fs.write_json(f1, { a = 1, b = "hello" })
    assert(ok, err)
    assert(os_w.fs.is_file(f1))
    assert(os_w.fs.is_dir(os_w.path.dirname(f1)))

    local tbl, rerr = os_w.fs.read_json(f1)
    assert(tbl and tbl.a == 1 and tbl.b == "hello", rerr)

    assert(os_w.fs.copy_file(f1, f2))
    assert(os_w.fs.exists(f2))
    assert(os_w.fs.unlink(f2))
    assert(not os_w.fs.exists(f2))

    vim.fn.delete(base, "rf")
end)

test("proc run_sync and run_async", function()
    local os_w = require("os_wrapper")
    local r = os_w.proc.run_sync({ "git", "--version" })
    assert(r.ok and r.stdout:find("git version", 1, true), "sync git failed: " .. r.stderr)

    local async_res
    os_w.proc.run_async({ "git", "--version" }, function(res)
        async_res = res
    end)
    vim.wait(5000, function()
        return async_res ~= nil
    end)
    assert(async_res and async_res.ok and async_res.stdout:find("git version", 1, true))
end)

test("fs copy_file propagates mkdir_p failure", function()
    local os_w = require("os_wrapper")
    local base = os_w.path.join(vim.fn.tempname() .. "_os_wrapper_copy_err")
    local src = os_w.path.join(base, "src.txt")
    local blocker = os_w.path.join(base, "blocker")
    assert(os_w.fs.write_file(src, "hello"))
    assert(os_w.fs.write_file(blocker, "not a dir"))

    local ok, err = os_w.fs.copy_file(src, os_w.path.join(blocker, "sub", "dst.txt"))
    assert(ok == false and type(err) == "string" and err ~= "", "copy_file should fail when parent dir creation fails")

    vim.fn.delete(base, "rf")
end)

test("env exposes OS and dirs", function()
    local os_w = require("os_wrapper")
    assert(type(os_w.env.is_windows()) == "boolean")
    assert(os_w.env.home() ~= "")
    assert(os_w.env.config_dir() ~= "")
    assert(os_w.fs.is_dir(os_w.env.temp_dir()))
end)

print(string.format("Summary: %d passed, %d failed", passed, failed))
if failed > 0 then
    vim.cmd("cquit 1")
end
