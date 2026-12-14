-- $Id: testes/memerr.lua $
-- See Copyright Notice in file lua.h


local function checkerr (msg, f, ...)
  local stat, err = pcall(f, ...)
  assert(not stat and string.find(err, msg))
end

if T==nil then
  (Message or print)
      ('\n >>> testC not active: skipping memory error tests <<<\n')
  return
end

print("testing memory-allocation errors")

local debug = require "debug"

local pack = table.pack

-- standard error message for memory errors
local MEMERRMSG = "not enough memory"


-- memory error in panic function
T.totalmem(T.totalmem()+10000)   -- set low memory limit (+10k)
assert(T.checkpanic("newuserdata 20000") == MEMERRMSG)
T.totalmem(0)          -- restore high limit


do  print("testing emergency collection when resizing weak table")
  collectgarbage('stop')

  local t = setmetatable(table.create(128), {__mode = 'v'})
  t[1], t[2], t[128] = true, true, {}

  -- Allow allocation of the new hash, but force the subsequent
  -- replacement-array allocation to fail and trigger emergency GC.
  local hashbytes = 2 * T.sizes().Node   -- size for the new hash
  T.totalmem(T.totalmem() + hashbytes)
  t[129] = true   -- rehash
  T.totalmem(0)

  assert(rawget(t, 128) == nil)    -- table at t[128] properly collected

  collectgarbage('restart')
  print('+')
end


-- {==================================================================
-- Testing memory limits
-- ===================================================================

checkerr("block too big", T.newuserdata, math.maxinteger)
collectgarbage()
local f = load"local a={}; for i=1,100000 do a[i]=i end"
T.alloccount(10)
checkerr(MEMERRMSG, f)
T.alloccount()          -- remove limit


-- preallocate stack space
local function deep (n) if n > 0 then deep(n - 1) end end


-- test memory errors; increase limit for maximum memory by steps,
-- so that we get memory errors in all allocations of a given
-- task, until there is enough memory to complete the task without
-- errors.
local function testbytes (s, f)
  collectgarbage()
  local M = T.totalmem()
  local oldM = M
  local a,b = nil
  while true do
    collectgarbage(); collectgarbage()
    deep(4)
    T.totalmem(M)
    a, b = T.testC("pcall 0 1 0; pushstatus; return 2", f)
    T.totalmem(0)  -- remove limit
    if a and b == "OK" then break end       -- stop when no more errors
    if b ~= "OK" and b ~= MEMERRMSG then    -- not a memory error?
      error(a, 0)   -- propagate it
    end
    M = M + 7   -- increase memory limit
  end
  print(string.format("minimum memory for %s: %d bytes", s, M - oldM))
  return a
end

-- test memory errors; increase limit for number of allocations one
-- by one, so that we get memory errors in all allocations of a given
-- task, until there is enough allocations to complete the task without
-- errors.

local function testalloc (s, f)
  collectgarbage()
  local M = 0
  local a,b = nil
  while true do
    collectgarbage(); collectgarbage()
    deep(4)
    T.alloccount(M)
    a, b = T.testC("pcall 0 1 0; pushstatus; return 2", f)
    T.alloccount()  -- remove limit
    if a and b == "OK" then break end       -- stop when no more errors
    if b ~= "OK" and b ~= MEMERRMSG then    -- not a memory error?
      error(a, 0)   -- propagate it
    end
    M = M + 1   -- increase allocation limit
  end
  print(string.format("minimum allocations for %s: %d allocations", s, M))
  return M
end


local function testamem (s, f)
  local aloc = testalloc(s, f)
  local res = testbytes(s, f)
  return {aloc = aloc, res = res}
end


local b = testamem("function call", function () return 10 end)
assert(b.res == 10 and b.aloc == 0)

testamem("state creation", function ()
  local st = T.newstate()
  if st then T.closestate(st) end   -- close new state
  return st
end)

testamem("empty-table creation", function ()
  return {}
end)

testamem("string creation", function ()
  return "XXX" .. "YYY"
end)

testamem("coroutine creation", function()
           return coroutine.create(print)
end)

do  -- vararg tables
  local function pack (...t) return t end
  local b = testamem("vararg table", function ()
    return pack(10, 20, 30, 40, "hello")
  end)
  assert(b.aloc == 3)   -- new table uses three memory blocks
  -- table optimized away
  local function sel (n, ...arg) return arg[n] + arg.n end
  local b = testamem("optimized vararg table",
        function () return sel(2.0, 20, 30) end)
  assert(b.res == 32 and b.aloc == 0)   -- no memory needed for this case
end

-- testing to-be-closed variables
testamem("to-be-closed variables", function()
  local flag
  do
    local x <close> =
              setmetatable({}, {__close = function () flag = true end})
    flag = false
    local x = {}
  end
  return flag
end)


-- testing threads

-- get main thread from registry
local mt = T.testC("rawgeti R !M; return 1")
assert(type(mt) == "thread" and coroutine.running() == mt)



local function expand (n,s)
  if n==0 then return "" end
  local e = string.rep("=", n)
  return string.format("T.doonnewstack([%s[ %s;\n collectgarbage(); %s]%s])\n",
                              e, s, expand(n-1,s), e)
end

G=0; collectgarbage()
load(expand(20,"G=G+1"))()
assert(G==20); collectgarbage()
G = nil

testamem("running code on new thread", function ()
  return T.doonnewstack("local x=1") == 0  -- try to create thread
end)


do   -- external strings
  local str = string.rep("a", 100)
  testamem("creating external strings", function ()
    return T.externstr(str)
  end)
end


-- testing memory x compiler

testamem("loadstring", function ()
  return load("x=1")  -- try to do load a string
end)


local testprog = [[
local function foo () return end
local t = {"x"}
AA = "aaa"
for i = 1, #t do AA = AA .. t[i] end
return true
]]

-- testing memory x dofile
_G.AA = nil
local t =os.tmpname()
local f = assert(io.open(t, "w"))
f:write(testprog)
f:close()
testamem("dofile", function ()
  local a = loadfile(t)
  return a and a()
end)
assert(os.remove(t))
assert(_G.AA == "aaax")


-- other generic tests

testamem("gsub", function ()
  local a, b = string.gsub("alo alo", "(a)", function (x) return x..'b' end)
  return (a == 'ablo ablo')
end)

testamem("dump/undump", function ()
  local a = load(testprog)
  local b = a and string.dump(a)
  a = b and load(b)
  return a and a()
end)

_G.AA = nil

local t = os.tmpname()
testamem("file creation", function ()
  local f = assert(io.open(t, 'w'))
  assert (not io.open"nomenaoexistente")
  io.close(f);
  return not loadfile'nomenaoexistente'
end)
assert(os.remove(t))

testamem("table creation", function ()
  local a, lim = {}, 10
  for i=1,lim do a[i] = i; a[i..'a'] = {} end
  return (type(a[lim..'a']) == 'table' and a[lim] == lim)
end)

testamem("constructors", function ()
  local a = {10, 20, 30, 40, 50; a=1, b=2, c=3, d=4, e=5}
  return (type(a) == 'table' and a.e == 5)
end)

local a = 1
local close = nil
testamem("closure creation", function ()
  function close (b)
   return function (x) return b + x end
  end
  return (close(2)(4) == 6)
end)

testamem("using coroutines", function ()
  local a = coroutine.wrap(function ()
              coroutine.yield(string.rep("a", 10))
              return {}
            end)
  assert(string.len(a()) == 10)
  return a()
end)

do   -- auxiliary buffer
  local lim = 100
  local a = {}; for i = 1, lim do a[i] = "01234567890123456789" end
  testamem("auxiliary buffer", function ()
    return (#table.concat(a, ",") == 20*lim + lim - 1)
  end)
end

testamem("growing stack", function ()
  local function foo (n)
    if n == 0 then return 1 else return 1 + foo(n - 1) end
  end
  return foo(100)
end)


collectgarbage()
collectgarbage()
global io, T, setmetatable, collectgarbage, print

testamem("finalizers", function ()
  local X = false
  local obj = setmetatable({}, {__gc = function ()  X = true end})
  obj = nil
  T.resetCI()   -- remove extra CallInfos
  T.reallocstack(18)   -- remove extra stack slots
  collectgarbage()
  return X
end)

-- }==================================================================

global <const> assert, string, pcall

do   print("testing  memory error while formating error message")
  local fname = string.rep("a", 300)  -- long enough to need extra buffer
  local hist = "ff"    -- history of failures
  -- expected error message
  local exp = string.format("^cannot open file '%s'", fname)
  while true do
    T.allocfailhist(hist)
    local st, msg = pcall(io.input, fname)
    -- all errors must be either a memory error...
    if msg ~= "not enough memory" then
      T.allocfailhist("")
      -- ...or the expected error message
      assert(string.find(msg, exp))
      break
    end
    hist = "." .. hist   -- allow one more allocation before failure
  end
end


do
  print("testing error message construction using __name")
  -- Bug in 5.5.0: __name can be erased and then collected while
  -- the error message is being built.

  local a = {__name = string.rep("a", 300)}
  local t1 = setmetatable({}, a)

  -- when collected, it will erase __name from t1's metatable
  local t = setmetatable({}, {__gc = function () a.__name = nil end})

  local function foo(a, b) return a < b end

  -- stop-the-world collection
  local oldstm = collectgarbage("param", "stepmul", 0)
  local oldmode = collectgarbage("incremental")

  -- collect all garbage and finalize it
  collectgarbage(); collectgarbage()

  -- preallocate some stack frames
  deep(10)

  -- do not allocate anything after this point, until the point where
  -- Lua builds the error message.

  t = nil     -- allow it to be finalized

  -- This call will force a GC cycle on the next check, and then force
  -- an emergency collection when creating the error message, and that
  -- collection will collect __name before it is included in the message
  T.allocfailhist("gf.")

  -- raise an error to create error message that includes collected __name.
  local st, msg = pcall(foo, t1, 0)
  assert(string.find(msg, string.rep('a', 200)))

  -- restore original settings
  collectgarbage("param", "stepmul", oldstm)
  collectgarbage(oldmode)
end


do
  print("checking that GC doesn't run while inspecting another thread")
  global coroutine
  local co = coroutine.create(function (a) coroutine.yield(a) end)
  coroutine.resume(co)
  local X = false
  local t = setmetatable({}, {__gc = function () X = true end})

  -- getinfo creates one table (2 allocations: header + hash part;
  -- "__close" is anchored in this file) and then next check should run
  -- the GC---but it will not happen in getinfo because it stopped the GC!
  t = nil
  T.allocfailhist("..g")
  local info = debug.getinfo(co, 1)
  assert(not X and info.what == "Lua")
  -- next check runs the GC
  t = {}; assert(X)
end

do
  global table
  -- In 32-bit systems with 64-bit Lua, the maximum size for the array
  -- part of a table is (0xffffffff - 4)/9 == 477218587.
  print("creating some large tables")
  pcall(table.create, 477218587)
  pcall(table.create, 477218588)
end

print "Ok"


