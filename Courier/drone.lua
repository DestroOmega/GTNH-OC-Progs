-- Courier drone firmware (flash onto the drone's EEPROM; 4 KB max).
-- By Claude (Opus 5.5, Anthropic), directed by DestroOmega.
-- Needs: wireless card, navigation upgrade, inventory upgrade.
-- Obeys the courier controller on port 1340; does no planning itself.
local C,K=component,computer
local function px(t)local a=C.list(t)()return a and C.proxy(a)end
local d,m,n=px("drone"),px("modem"),px("navigation")
local P=1340
m.open(P)
d.setStatusText("Courier")
local function lt(c)pcall(d.setLightColor,c)end
lt(0x33FF66)
local O={}
function O.ping()
 return"pong",K.energy()/K.maxEnergy(),d.inventorySize()
end
function O.pos()
 local x,y,z=n.getPosition()
 if not x then return false,y end
 return true,x,y,z
end
function O.wp(r)
 local t,o=n.findWaypoints(tonumber(r)or 64),{}
 for i=1,#t do local w=t[i]
  o[#o+1]=w.label.."|"..w.position[1].."|"..w.position[2].."|"..w.position[3]
 end
 return table.concat(o,";")
end
-- Fly by an offset. Stuck = barely moving for 2 s: cancel the rest of
-- the move (aim at where we are) and report the position.
function O.move(dx,dy,dz)
 local x,y,z=n.getPosition()
 if not x then return false,"nopos" end
 local tx,ty,tz=x+dx,y+dy,z+dz
 lt(0xFFB000)
 d.move(dx,dy,dz)
 local still=0
 while true do
  if d.getOffset()<0.4 then lt(0x33FF66)return true end
  if d.getVelocity()<0.05 then still=still+1 else still=0 end
  if still>=8 then
   x,y,z=n.getPosition()
   d.move(x-tx,y-ty,z-tz)
   lt(0xFF3322)
   return false,"stuck",x,y,z
  end
  K.pullSignal(0.25)
 end
end
local function total()
 local t=0
 for s=1,d.inventorySize()do t=t+d.count(s)end
 return t
end
function O.suck(side)
 side=tonumber(side)or 0
 for s=1,d.inventorySize()do
  d.select(s)
  while d.space(s)>0 do
   local b=d.count(s)
   d.suck(side)
   if d.count(s)==b then break end
  end
 end
 d.select(1)
 return total()
end
function O.drop(side)
 side=tonumber(side)or 0
 for s=1,d.inventorySize()do
  if d.count(s)>0 then d.select(s)d.drop(side,d.count(s))end
 end
 d.select(1)
 return total()
end
O.inv=total
function O.light(c)lt(tonumber(c)or 0xFFFFFF)return true end
while true do
 local e,_,f,p,_,id,op,a,b,c=K.pullSignal()
 if e=="modem_message"and p==P and O[op]then
  local r=table.pack(pcall(O[op],a,b,c))
  if r[1]then m.send(f,P,"r",id,table.unpack(r,2,r.n))
  else m.send(f,P,"r",id,false,tostring(r[2]))end
 end
end
