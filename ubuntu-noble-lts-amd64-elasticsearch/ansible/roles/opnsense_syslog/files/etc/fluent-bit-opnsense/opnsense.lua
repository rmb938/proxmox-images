-- OPNsense syslog records, as parsed by opnsense-rfc5424 (parsers.conf) with the whole line
-- in `raw`. Each function returns a new record, so nothing else the parser made is kept.
-- fluent-bit's Lua is LuaJIT (Lua 5.1): no integer division operator.

-- Days from 1970-01-01 to y-m-d in the proleptic Gregorian calendar (Howard Hinnant's
-- days_from_civil). os.time would read the date as local time.
local function days_from_civil(y, m, d)
  if m <= 2 then
    y = y - 1
  end
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local mp = (m + 9) % 12
  local doy = math.floor((153 * mp + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  return era * 146097 + doe - 719468
end

-- An RFC 5424 TIMESTAMP (RFC 3339: 2027-01-01T12:00:00[.123456](Z|+01:00)) as Unix seconds;
-- nil for "-" (no time) or anything else.
local function rfc3339(s)
  if type(s) ~= "string" then
    return nil
  end
  local y, mo, d, h, mi, sec, frac, tz = string.match(s,
    "^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)(%.?%d*)([Zz+-].*)$")
  if not y or frac == "." then
    return nil
  end
  local offset = 0
  if tz ~= "Z" and tz ~= "z" then
    local sign, oh, om = string.match(tz, "^([+-])(%d%d):(%d%d)$")
    if not sign then
      return nil
    end
    offset = (tonumber(oh) * 60 + tonumber(om)) * 60
    if sign == "-" then
      offset = -offset
    end
  end
  local t = days_from_civil(tonumber(y), tonumber(mo), tonumber(d)) * 86400
    + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(sec) - offset
  if frac ~= "" then
    t = t + tonumber("0" .. frac)
  end
  return t
end

local function not_nil(value)
  if value == "-" then
    return nil
  end
  return value
end

-- What the host fluent-bit (ansible-bootstrap-role) puts on every doc, so OPNsense's show up
-- the same way in Kibana: host.name = the sending host (OPNsense's hostname from the header),
-- service.name = the program (like its file docs), cloud.* = where it runs (same as the
-- index names in fluent-bit.conf).
local function common(record, doc)
  doc.host = {name = not_nil(record.host)}
  doc.service = {name = not_nil(record.ident)}
  doc.cloud = {provider = "hl", region = "us-homelab1"}
  return doc
end

-- filterlog: the raw line in `message` + the common fields. Elastic's pfSense pipeline
-- renames message to event.original and parses the header and the CSV itself (it sets
-- @timestamp too); it leaves host.* and service.* alone.
function filterlog(tag, timestamp, record)
  return 1, rfc3339(record.time) or timestamp, common(record, {message = record.raw})
end

-- audit: the RFC 5424 header as ECS log.syslog.*, the common fields, the message and the raw
-- line. No pipeline parses these.
function audit(tag, timestamp, record)
  local syslog = {
    hostname = not_nil(record.host),
    appname = not_nil(record.ident),
    procid = not_nil(record.pid),
    msgid = not_nil(record.msgid),
  }
  local pri = tonumber(record.pri)
  if pri then
    syslog.priority = pri
    syslog.facility = {code = math.floor(pri / 8)}
    syslog.severity = {code = pri % 8}
  end
  return 1, rfc3339(record.time) or timestamp, common(record, {
    message = record.message,
    log = {syslog = syslog},
    event = {original = record.raw},
  })
end
