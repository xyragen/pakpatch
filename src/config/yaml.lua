-- Copyright (C) 2026 Xyragen
-- Proprietary Software
-- All Rights Reserved.
--
-- Use of this software is permitted only as authorized
-- under an applicable license agreement.
--
-- Unauthorized copying, modification, or redistribution
-- of the source code is prohibited.

-- A self contained YAML parser and emitter for the subset used by package
-- configuration and manifests. It supports block mappings and sequences,
-- comments, single and double quoted scalars, literal and folded block scalars,
-- flow sequences and mappings, and plain scalars with booleans, null, and
-- number coercion. Anchors, aliases, tags, and multiple documents are rejected.

local yaml = {}

local SEQUENCE_TAG = { __yamlType = "sequence" }
local MAPPING_TAG = { __yamlType = "mapping" }
local NULL = setmetatable({}, { __tostring = function() return "null" end })
yaml.null = NULL

function yaml.sequence(t)
    t = t or {}
    return setmetatable(t, SEQUENCE_TAG)
end

function yaml.mapping(t)
    t = t or {}
    return setmetatable(t, MAPPING_TAG)
end

function yaml.isSequence(value)
    if type(value) ~= "table" then
        return false
    end
    local mt = getmetatable(value)
    if mt == SEQUENCE_TAG then
        return true
    end
    if mt == MAPPING_TAG then
        return false
    end
    local count = 0
    for k in pairs(value) do
        if type(k) ~= "number" then
            return false
        end
        count = count + 1
    end
    if count == 0 then
        return false
    end
    for i = 1, count do
        if value[i] == nil then
            return false
        end
    end
    return true
end

function yaml.isMapping(value)
    if type(value) ~= "table" then
        return false
    end
    local mt = getmetatable(value)
    if mt == MAPPING_TAG then
        return true
    end
    if mt == SEQUENCE_TAG then
        return false
    end
    return not yaml.isSequence(value)
end

function yaml.isNull(value)
    return value == NULL
end

function yaml.collectionType(value)
    if type(value) ~= "table" or value == NULL then
        return nil
    end
    local mt = getmetatable(value)
    if mt == SEQUENCE_TAG then
        return "sequence"
    end
    if mt == MAPPING_TAG then
        return "mapping"
    end
    return nil
end

local function isQuoteBoundary(last, lastIndex)
    if last == nil then
        return true
    end
    if last == "-" or last == "?" then
        return lastIndex == 1
    end
    return last == ":" or last == "[" or last == "{" or last == ","
end

local function stripComment(text)
    local single = false
    local double = false
    local escaped = false
    local lastNonSpace = nil
    local lastIndex = nil
    local i = 1
    while i <= #text do
        local c = text:sub(i, i)
        if double then
            if escaped then
                escaped = false
            elseif c == "\\" then
                escaped = true
            elseif c == '"' then
                double = false
                lastNonSpace = c
                lastIndex = i
            end
        elseif single then
            if c == "'" then
                if text:sub(i + 1, i + 1) == "'" then
                    i = i + 1
                else
                    single = false
                    lastNonSpace = c
                    lastIndex = i
                end
            end
        elseif c == '"' and isQuoteBoundary(lastNonSpace, lastIndex) then
            double = true
        elseif c == "'" and isQuoteBoundary(lastNonSpace, lastIndex) then
            single = true
        elseif c == "#" and (i == 1 or text:sub(i - 1, i - 1):match("%s")) then
            return text:sub(1, i - 1):gsub("%s+$", "")
        elseif not c:match("%s") then
            lastNonSpace = c
            lastIndex = i
        end
        i = i + 1
    end
    return text:gsub("%s+$", "")
end

local function findKeyColon(text)
    local single = false
    local double = false
    local escaped = false
    local depth = 0
    local lastNonSpace = nil
    local lastIndex = nil
    local i = 1
    while i <= #text do
        local c = text:sub(i, i)
        if double then
            if escaped then
                escaped = false
            elseif c == "\\" then
                escaped = true
            elseif c == '"' then
                double = false
                lastNonSpace = c
                lastIndex = i
            end
        elseif single then
            if c == "'" then
                if text:sub(i + 1, i + 1) == "'" then
                    i = i + 1
                else
                    single = false
                    lastNonSpace = c
                    lastIndex = i
                end
            end
        elseif c == '"' and isQuoteBoundary(lastNonSpace, lastIndex) then
            double = true
        elseif c == "'" and isQuoteBoundary(lastNonSpace, lastIndex) then
            single = true
        elseif c == "[" or c == "{" then
            depth = depth + 1
            lastNonSpace = c
            lastIndex = i
        elseif c == "]" or c == "}" then
            depth = depth - 1
            lastNonSpace = c
            lastIndex = i
        elseif c == ":" and depth == 0 then
            local nextChar = text:sub(i + 1, i + 1)
            if nextChar == "" or nextChar == " " or nextChar == "\t" then
                return i
            end
            lastNonSpace = c
            lastIndex = i
        elseif not c:match("%s") then
            lastNonSpace = c
            lastIndex = i
        end
        i = i + 1
    end
    return nil
end

local function splitMapEntry(text)
    local pos = findKeyColon(text)
    if not pos then
        return nil
    end
    local keyText = text:sub(1, pos - 1):gsub("^%s+", ""):gsub("%s+$", "")
    local rest = text:sub(pos + 1):gsub("^%s+", "")
    return keyText, rest
end

local function isSequenceLine(content)
    return content == "-" or content:match("^%-%s") ~= nil
end

local parseScalar

local function parseDoubleQuoted(text, lineNo)
    local out = {}
    local i = 2
    while i <= #text do
        local c = text:sub(i, i)
        if c == '"' then
            if i ~= #text then
                error("YAML line " .. lineNo .. ": unexpected characters after quoted scalar")
            end
            return table.concat(out)
        elseif c == "\\" then
            i = i + 1
            local esc = text:sub(i, i)
            local map = {
                n = "\n",
                t = "\t",
                r = "\r",
                b = "\b",
                f = "\f",
                ["\\"] = "\\",
                ['"'] = '"',
                ["/"] = "/",
                ["0"] = "\0",
                ["a"] = "\a",
                ["v"] = "\v",
                ["e"] = "\27",
                [" "] = " ",
            }
            if map[esc] then
                out[#out + 1] = map[esc]
            elseif esc == "x" then
                local hex = text:sub(i + 1, i + 2)
                if not hex:match("^%x%x$") then
                    error("YAML line " .. lineNo .. ": invalid \\x escape")
                end
                out[#out + 1] = string.char(tonumber(hex, 16))
                i = i + 2
            elseif esc == "u" then
                local hex = text:sub(i + 1, i + 4)
                if not hex:match("^%x%x%x%x$") then
                    error("YAML line " .. lineNo .. ": invalid \\u escape")
                end
                local code = tonumber(hex, 16)
                if code > 127 then
                    error("YAML line " .. lineNo .. ": non-ASCII \\u escapes are not supported")
                end
                out[#out + 1] = string.char(code)
                i = i + 4
            elseif esc == "" then
                error("YAML line " .. lineNo .. ": unterminated escape")
            else
                error("YAML line " .. lineNo .. ": unsupported escape \\" .. esc)
            end
        else
            out[#out + 1] = c
        end
        i = i + 1
    end
    error("YAML line " .. lineNo .. ": unterminated double quoted scalar")
end

local function parseSingleQuoted(text, lineNo)
    local out = {}
    local i = 2
    while i <= #text do
        local c = text:sub(i, i)
        if c == "'" then
            if text:sub(i + 1, i + 1) == "'" then
                out[#out + 1] = "'"
                i = i + 1
            else
                if i ~= #text then
                    error("YAML line " .. lineNo .. ": unexpected characters after quoted scalar")
                end
                return table.concat(out)
            end
        else
            out[#out + 1] = c
        end
        i = i + 1
    end
    error("YAML line " .. lineNo .. ": unterminated single quoted scalar")
end

local function parsePlainScalar(text)
    local trimmed = text:gsub("^%s+", ""):gsub("%s+$", "")
    if trimmed == "" then
        return NULL
    end
    if trimmed == "~" or trimmed == "null" or trimmed == "Null" or trimmed == "NULL" then
        return NULL
    end
    if trimmed == "true" or trimmed == "True" or trimmed == "TRUE" then
        return true
    end
    if trimmed == "false" or trimmed == "False" or trimmed == "FALSE" then
        return false
    end
    if trimmed:match("^[-+]?[0-9]+$") and not trimmed:match("^[-+]?0[0-9]+$") then
        return tonumber(trimmed)
    end
    if trimmed:match("^[-+]?%d+%.%d+$") then
        return tonumber(trimmed)
    end
    if trimmed:match("^[-+]?%d+[eE][-+]?%d+$") or trimmed:match("^[-+]?%d+%.%d+[eE][-+]?%d+$") then
        return tonumber(trimmed)
    end
    return trimmed
end

parseScalar = function(text, lineNo)
    local trimmed = text:gsub("^%s+", ""):gsub("%s+$", "")
    if trimmed == "" then
        return NULL
    end
    local first = trimmed:sub(1, 1)
    if first == '"' then
        return parseDoubleQuoted(trimmed, lineNo)
    elseif first == "'" then
        return parseSingleQuoted(trimmed, lineNo)
    elseif first == "!" or first == "&" or first == "*" then
        error("YAML line " .. lineNo .. ": anchors, aliases, and tags are not supported")
    end
    return parsePlainScalar(trimmed)
end

local FlowParser = {}
FlowParser.__index = FlowParser

function FlowParser:skipSpace()
    while self.pos <= #self.text and self.text:sub(self.pos, self.pos):match("%s") do
        self.pos = self.pos + 1
    end
end

function FlowParser:parseValue(isKey)
    self:skipSpace()
    local c = self.text:sub(self.pos, self.pos)
    if c == "[" then
        return self:parseSequence()
    elseif c == "{" then
        return self:parseMapping()
    elseif c == '"' then
        local start = self.pos
        self.pos = self.pos + 1
        local escaped = false
        while self.pos <= #self.text do
            local ch = self.text:sub(self.pos, self.pos)
            if escaped then
                escaped = false
            elseif ch == "\\" then
                escaped = true
            elseif ch == '"' then
                self.pos = self.pos + 1
                return parseDoubleQuoted(self.text:sub(start, self.pos - 1), self.lineNo)
            end
            self.pos = self.pos + 1
        end
        error("YAML line " .. self.lineNo .. ": unterminated flow quoted scalar")
    elseif c == "'" then
        local start = self.pos
        self.pos = self.pos + 1
        while self.pos <= #self.text do
            local ch = self.text:sub(self.pos, self.pos)
            if ch == "'" then
                if self.text:sub(self.pos + 1, self.pos + 1) == "'" then
                    self.pos = self.pos + 2
                else
                    self.pos = self.pos + 1
                    return parseSingleQuoted(self.text:sub(start, self.pos - 1), self.lineNo)
                end
            else
                self.pos = self.pos + 1
            end
        end
        error("YAML line " .. self.lineNo .. ": unterminated flow quoted scalar")
    end
    local start = self.pos
    local firstColon = nil
    local brokeOnColon = false
    while self.pos <= #self.text do
        local ch = self.text:sub(self.pos, self.pos)
        if ch == "," or ch == "]" or ch == "}" then
            break
        end
        if ch == ":" then
            local nextChar = self.text:sub(self.pos + 1, self.pos + 1)
            if nextChar == "" or nextChar:match("%s") or nextChar == "," or nextChar == "]" or nextChar == "}" then
                brokeOnColon = true
                break
            elseif isKey and not firstColon then
                firstColon = self.pos
            end
        end
        self.pos = self.pos + 1
    end
    if isKey and not brokeOnColon and firstColon then
        self.pos = firstColon
    end
    local raw = self.text:sub(start, self.pos - 1)
    return parseScalar(raw, self.lineNo)
end

function FlowParser:parseSequence()
    self.pos = self.pos + 1
    local result = yaml.sequence({})
    self:skipSpace()
    if self.text:sub(self.pos, self.pos) == "]" then
        self.pos = self.pos + 1
        return result
    end
    while true do
        result[#result + 1] = self:parseValue()
        self:skipSpace()
        local c = self.text:sub(self.pos, self.pos)
        if c == "," then
            self.pos = self.pos + 1
            self:skipSpace()
            if self.text:sub(self.pos, self.pos) == "]" then
                self.pos = self.pos + 1
                return result
            end
        elseif c == "]" then
            self.pos = self.pos + 1
            return result
        else
            error("YAML line " .. self.lineNo .. ": expected ',' or ']' in flow sequence")
        end
    end
end

function FlowParser:parseMapping()
    self.pos = self.pos + 1
    local result = yaml.mapping({})
    self:skipSpace()
    if self.text:sub(self.pos, self.pos) == "}" then
        self.pos = self.pos + 1
        return result
    end
    while true do
        self:skipSpace()
        local key = self:parseValue(true)
        if type(key) ~= "string" and type(key) ~= "number" then
            error("YAML line " .. self.lineNo .. ": flow mapping key must be a scalar")
        end
        key = tostring(key)
        self:skipSpace()
        if self.text:sub(self.pos, self.pos) ~= ":" then
            error("YAML line " .. self.lineNo .. ": expected ':' in flow mapping")
        end
        self.pos = self.pos + 1
        self:skipSpace()
        local value
        local nextChar = self.text:sub(self.pos, self.pos)
        if nextChar == "," or nextChar == "}" then
            value = NULL
        else
            value = self:parseValue()
        end
        if result[key] ~= nil then
            error("YAML line " .. self.lineNo .. ": duplicate key '" .. key .. "'")
        end
        result[key] = value
        self:skipSpace()
        local c = self.text:sub(self.pos, self.pos)
        if c == "," then
            self.pos = self.pos + 1
            self:skipSpace()
            if self.text:sub(self.pos, self.pos) == "}" then
                self.pos = self.pos + 1
                return result
            end
        elseif c == "}" then
            self.pos = self.pos + 1
            return result
        else
            error("YAML line " .. self.lineNo .. ": expected ',' or '}' in flow mapping")
        end
    end
end

local Parser = {}
Parser.__index = Parser

function Parser.new(text)
    if type(text) ~= "string" then
        error("YAML input must be a string", 2)
    end
    text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    if text:sub(1, 3) == "\239\187\191" then
        text = text:sub(4)
    end
    local lines = {}
    local start = 1
    local lineNo = 0
    while start <= #text do
        local nl = text:find("\n", start, true)
        lineNo = lineNo + 1
        local raw
        if nl then
            raw = text:sub(start, nl - 1)
            start = nl + 1
        else
            raw = text:sub(start)
            start = #text + 1
        end
        local leading = raw:match("^[ \t]*") or ""
        local after = raw:sub(#leading + 1)
        local indent = #leading
        local hasTab = leading:find("\t", 1, true) ~= nil
        local stripped = stripComment(after)
        local content = stripped:gsub("^%s+", ""):gsub("%s+$", "")
        lines[#lines + 1] = {
            raw = raw,
            after = after,
            indent = indent,
            hasTab = hasTab,
            content = content,
            blank = content == "",
            rawBlank = raw:match("^[ \t]*$") ~= nil,
            lineNo = lineNo,
        }
    end
    return setmetatable({ lines = lines, pos = 1, n = #lines }, Parser)
end

function Parser:skipBlank()
    while self.pos <= self.n do
        local line = self.lines[self.pos]
        if line.blank then
            self.pos = self.pos + 1
        elseif line.hasTab then
            error("YAML line " .. line.lineNo .. ": tabs are not allowed for indentation")
        else
            break
        end
    end
end

function Parser:peek()
    self:skipBlank()
    if self.pos > self.n then
        return nil
    end
    return self.lines[self.pos]
end

function Parser:parseBlockScalar(header, parentIndent, lineNo)
    local style = header:sub(1, 1)
    local modifier = header:sub(2):gsub("%s+$", "")
    local chomping = ""
    local explicitIndent = nil
    for i = 1, #modifier do
        local c = modifier:sub(i, i)
        if c == "-" or c == "+" then
            if chomping ~= "" then
                error("YAML line " .. lineNo .. ": invalid block scalar header")
            end
            chomping = c
        elseif c:match("%d") and tonumber(c) >= 1 and tonumber(c) <= 9 then
            if explicitIndent then
                error("YAML line " .. lineNo .. ": invalid block scalar header")
            end
            explicitIndent = tonumber(c)
        else
            error("YAML line " .. lineNo .. ": invalid block scalar header")
        end
    end
    local contentIndent
    if explicitIndent then
        contentIndent = parentIndent + explicitIndent
    else
        local scan = self.pos
        while scan <= self.n do
            local line = self.lines[scan]
            if line.rawBlank then
                scan = scan + 1
            elseif line.hasTab then
                error("YAML line " .. line.lineNo .. ": tabs are not allowed for indentation")
            elseif line.indent > parentIndent then
                contentIndent = line.indent
                break
            else
                break
            end
        end
    end
    local rawLines = {}
    if contentIndent then
        while self.pos <= self.n do
            local line = self.lines[self.pos]
            if line.rawBlank then
                rawLines[#rawLines + 1] = ""
                self.pos = self.pos + 1
            elseif line.indent >= contentIndent then
                if line.raw:sub(1, contentIndent):find("\t", 1, true) then
                    error("YAML line " .. line.lineNo .. ": tabs are not allowed for indentation")
                end
                rawLines[#rawLines + 1] = line.raw:sub(contentIndent + 1)
                self.pos = self.pos + 1
            elseif line.indent > parentIndent then
                error("YAML line " .. line.lineNo .. ": invalid indentation in block scalar")
            else
                break
            end
        end
    end
    local content
    if style == "|" then
        content = table.concat(rawLines, "\n")
    else
        local out = {}
        for i, line in ipairs(rawLines) do
            if i == 1 then
                out[#out + 1] = line
            elseif line == "" then
                out[#out + 1] = "\n"
            elseif rawLines[i - 1] == "" then
                out[#out + 1] = line
            else
                out[#out + 1] = " " .. line
            end
        end
        content = table.concat(out)
    end
    if chomping == "-" then
        content = content:gsub("\n+$", "")
    elseif chomping == "+" then
        if #rawLines > 0 then
            content = content .. "\n"
        end
    else
        content = content:gsub("\n+$", "")
        if #rawLines > 0 and not (#rawLines == 1 and rawLines[1] == "") then
            content = content .. "\n"
        end
    end
    return content
end

function Parser:parseInlineValue(text, parentIndent, lineNo, allowBlock)
    local trimmed = text:gsub("^%s+", ""):gsub("%s+$", "")
    if trimmed == "" then
        return NULL
    end
    local first = trimmed:sub(1, 1)
    if allowBlock and (first == "|" or first == ">") then
        return self:parseBlockScalar(trimmed, parentIndent, lineNo)
    end
    if first == "[" or first == "{" then
        local flow = setmetatable({ text = trimmed, pos = 1, lineNo = lineNo }, { __index = FlowParser })
        local value = flow:parseValue()
        flow:skipSpace()
        if flow.pos <= #flow.text then
            error("YAML line " .. lineNo .. ": unexpected characters after flow collection")
        end
        return value
    end
    return parseScalar(trimmed, lineNo)
end

function Parser:parseKeyText(keyText, lineNo)
    if keyText == "" then
        error("YAML line " .. lineNo .. ": empty mapping key")
    end
    local first = keyText:sub(1, 1)
    local key
    if first == '"' or first == "'" then
        key = parseScalar(keyText, lineNo)
        if type(key) ~= "string" then
            error("YAML line " .. lineNo .. ": quoted key must be a string")
        end
    else
        key = keyText
    end
    if key == "" then
        error("YAML line " .. lineNo .. ": empty mapping key")
    end
    return key
end

function Parser:parseNestedValue(parentIndent, allowSameIndentSeq)
    local nextLine = self:peek()
    if not nextLine then
        return NULL
    end
    if nextLine.content == "..." then
        return NULL
    end
    if nextLine.indent > parentIndent then
        return self:parseNode(nextLine.indent)
    end
    if allowSameIndentSeq and nextLine.indent == parentIndent and isSequenceLine(nextLine.content) then
        return self:parseSequence(parentIndent)
    end
    return NULL
end

function Parser:parseMapEntryInto(result, text, mapIndent, lineNo)
    local keyText, rest = splitMapEntry(text)
    if not keyText then
        error("YAML line " .. lineNo .. ": expected 'key: value' mapping entry")
    end
    local key = self:parseKeyText(keyText, lineNo)
    if result[key] ~= nil then
        error("YAML line " .. lineNo .. ": duplicate key '" .. key .. "'")
    end
    local value
    if rest == "" then
        value = self:parseNestedValue(mapIndent, true)
    else
        value = self:parseInlineValue(rest, mapIndent, lineNo, true)
    end
    result[key] = value
end

function Parser:parseMapping(indent)
    local result = yaml.mapping({})
    while true do
        local line = self:peek()
        if not line then
            break
        end
        if line.content == "..." or line.content == "---" then
            break
        end
        if line.indent < indent then
            break
        end
        if line.indent > indent then
            error("YAML line " .. line.lineNo .. ": unexpected indentation")
        end
        if isSequenceLine(line.content) then
            break
        end
        self.pos = self.pos + 1
        self:parseMapEntryInto(result, line.content, indent, line.lineNo)
    end
    return result
end

function Parser:parseSequence(indent)
    local result = yaml.sequence({})
    while true do
        local line = self:peek()
        if not line then
            break
        end
        if line.indent ~= indent or not isSequenceLine(line.content) then
            break
        end
        self.pos = self.pos + 1
        local content = line.content
        local rest
        if content == "-" then
            rest = ""
        else
            rest = content:sub(2):gsub("^%s+", "")
        end
        if rest == "" then
            local value = self:parseNestedValue(indent, false)
            result[#result + 1] = value
        else
            local keyText, valueText = splitMapEntry(rest)
            if keyText then
                local dashSpaces = 1
                local afterDash = line.content:sub(2)
                dashSpaces = #(afterDash:match("^%s*") or "")
                local mapIndent = indent + 1 + dashSpaces
                local map = yaml.mapping({})
                local key = self:parseKeyText(keyText, line.lineNo)
                if map[key] ~= nil then
                    error("YAML line " .. line.lineNo .. ": duplicate key '" .. key .. "'")
                end
                local value
                if valueText == "" then
                    value = self:parseNestedValue(mapIndent, true)
                else
                    value = self:parseInlineValue(valueText, mapIndent, line.lineNo, true)
                end
                map[key] = value
                while true do
                    local nextLine = self:peek()
                    if not nextLine then
                        break
                    end
                    if nextLine.content == "..." or nextLine.content == "---" then
                        break
                    end
                    if nextLine.indent < mapIndent then
                        break
                    end
                    if nextLine.indent > mapIndent then
                        error("YAML line " .. nextLine.lineNo .. ": unexpected indentation")
                    end
                    if isSequenceLine(nextLine.content) then
                        break
                    end
                    self.pos = self.pos + 1
                    self:parseMapEntryInto(map, nextLine.content, mapIndent, nextLine.lineNo)
                end
                result[#result + 1] = map
            else
                local value = self:parseInlineValue(rest, indent, line.lineNo, true)
                result[#result + 1] = value
            end
        end
    end
    return result
end

function Parser:parseNode(indent)
    local line = self:peek()
    if not line then
        return NULL
    end
    if line.content == "---" or line.content == "..." then
        return NULL
    end
    if isSequenceLine(line.content) then
        return self:parseSequence(indent)
    end
    if findKeyColon(line.content) then
        return self:parseMapping(indent)
    end
    self.pos = self.pos + 1
    return self:parseInlineValue(line.content, indent, line.lineNo, true)
end

function Parser:parseDocument()
    while self.pos <= self.n do
        local line = self.lines[self.pos]
        if line.blank then
            self.pos = self.pos + 1
        elseif line.hasTab then
            error("YAML line " .. line.lineNo .. ": tabs are not allowed for indentation")
        elseif line.content == "---" then
            self.pos = self.pos + 1
            break
        else
            break
        end
    end
    local line = self:peek()
    if not line or line.content == "..." then
        return NULL
    end
    local rootIndent = line.indent
    local result = self:parseNode(rootIndent)
    local trailing = self:peek()
    if trailing then
        if trailing.content == "---" then
            local scan = self.pos
            while scan <= self.n do
                local l = self.lines[scan]
                if not l.blank then
                    error("YAML line " .. l.lineNo .. ": multiple YAML documents are not supported")
                end
                scan = scan + 1
            end
            return result
        elseif trailing.content == "..." then
            local scan = self.pos + 1
            while scan <= self.n do
                local extra = self.lines[scan]
                if not extra.blank then
                    if extra.content == "---" then
                        error("YAML line " .. extra.lineNo .. ": multiple YAML documents are not supported")
                    end
                    error("YAML line " .. extra.lineNo .. ": unexpected trailing content")
                end
                scan = scan + 1
            end
        else
            error("YAML line " .. trailing.lineNo .. ": unexpected trailing content")
        end
    end
    return result
end

function yaml.parse(text)
    local parser = Parser.new(text)
    return parser:parseDocument()
end

local function escapeDouble(text)
    local out = { '"' }
    for i = 1, #text do
        local byte = text:byte(i)
        local c = text:sub(i, i)
        if c == "\\" then
            out[#out + 1] = "\\\\"
        elseif c == '"' then
            out[#out + 1] = '\\"'
        elseif c == "\n" then
            out[#out + 1] = "\\n"
        elseif c == "\r" then
            out[#out + 1] = "\\r"
        elseif c == "\t" then
            out[#out + 1] = "\\t"
        elseif byte < 32 or byte == 127 then
            out[#out + 1] = string.format("\\x%02x", byte)
        else
            out[#out + 1] = c
        end
    end
    out[#out + 1] = '"'
    return table.concat(out)
end

local RESERVED_SCALARS = {
    ["null"] = true, ["Null"] = true, ["NULL"] = true, ["~"] = true,
    ["true"] = true, ["True"] = true, ["TRUE"] = true,
    ["false"] = true, ["False"] = true, ["FALSE"] = true,
}

local function isPlainSafe(text)
    if text == "" then
        return false
    end
    if RESERVED_SCALARS[text] then
        return false
    end
    if text:match("^%s") or text:match("%s$") then
        return false
    end
    local first = text:sub(1, 1)
    if first == "-" and (text == "-" or text:sub(2, 2):match("%s")) then
        return false
    end
    if first == "?" or first == ":" then
        if #text == 1 or text:sub(2, 2):match("%s") then
            return false
        end
    end
    if first == "," or first == "[" or first == "]" or first == "{" or first == "}"
        or first == "#" or first == "&" or first == "*" or first == "!" or first == "|"
        or first == ">" or first == "'" or first == '"' or first == "%" or first == "@"
        or first == "`" then
        return false
    end
    if text:find(": ", 1, true) or text:match(":$") then
        return false
    end
    if text:find(" #", 1, true) then
        return false
    end
    if text:match("[\n\r\t%z\1-\8\11\12\14-\31\127]") then
        return false
    end
    if text == "---" or text == "..." then
        return false
    end
    if text:match("^[-+]?%d+$") or text:match("^[-+]?%d+%.%d+$")
        or text:match("^[-+]?%d+[eE][-+]?%d+$")
        or text:match("^[-+]?%d+%.%d+[eE][-+]?%d+$") then
        return false
    end
    return true
end

local function formatScalar(value)
    if value == NULL then
        return "null"
    end
    local kind = type(value)
    if kind == "string" then
        if isPlainSafe(value) then
            return value
        end
        return escapeDouble(value)
    elseif kind == "number" then
        if value ~= value or value == math.huge or value == -math.huge then
            error("cannot emit non-finite YAML number")
        end
        if value == math.floor(value) and math.abs(value) < 1e15 then
            return string.format("%.0f", value)
        end
        return string.format("%.14g", value)
    elseif kind == "boolean" then
        return value and "true" or "false"
    else
        error("cannot emit scalar of type " .. kind)
    end
end

local function formatKey(key)
    local text = tostring(key)
    if isPlainSafe(text) and not text:find("[%[%]{}]") then
        return text
    end
    return escapeDouble(text)
end

local function sortedKeys(map)
    local keys = {}
    for key in pairs(map) do
        if map[key] ~= nil then
            keys[#keys + 1] = key
        end
    end
    table.sort(keys, function(a, b)
        return tostring(a) < tostring(b)
    end)
    return keys
end

local function isEmptyTable(value)
    return type(value) == "table" and next(value) == nil
end

local emitSequenceLines

local function emitMappingLines(map, indent, lines)
    local prefix = string.rep(" ", indent)
    for _, key in ipairs(sortedKeys(map)) do
        local value = map[key]
        local keyText = formatKey(key)
        if type(value) == "table" and not yaml.isNull(value) then
            local seq = yaml.isSequence(value)
            local empty = isEmptyTable(value)
            if empty then
                lines[#lines + 1] = prefix .. keyText .. ": " .. (seq and "[]" or "{}")
            elseif seq then
                lines[#lines + 1] = prefix .. keyText .. ":"
                emitSequenceLines(value, indent + 2, lines)
            else
                lines[#lines + 1] = prefix .. keyText .. ":"
                emitMappingLines(value, indent + 2, lines)
            end
        else
            lines[#lines + 1] = prefix .. keyText .. ": " .. formatScalar(value)
        end
    end
end

emitSequenceLines = function(seq, indent, lines)
    local prefix = string.rep(" ", indent)
    for _, item in ipairs(seq) do
        if type(item) == "table" and not yaml.isNull(item) then
            local seqItem = yaml.isSequence(item)
            local empty = isEmptyTable(item)
            if empty then
                lines[#lines + 1] = prefix .. "- " .. (seqItem and "[]" or "{}")
            elseif seqItem then
                lines[#lines + 1] = prefix .. "-"
                emitSequenceLines(item, indent + 2, lines)
            else
                local childLines = {}
                emitMappingLines(item, indent + 2, childLines)
                if #childLines > 0 then
                    childLines[1] = prefix .. "- " .. childLines[1]:sub(indent + 3)
                end
                for _, childLine in ipairs(childLines) do
                    lines[#lines + 1] = childLine
                end
            end
        else
            lines[#lines + 1] = prefix .. "- " .. formatScalar(item)
        end
    end
end

function yaml.emit(value)
    local lines = {}
    if type(value) == "table" and not yaml.isNull(value) then
        if yaml.isSequence(value) then
            if isEmptyTable(value) then
                return "[]\n"
            end
            emitSequenceLines(value, 0, lines)
        else
            if isEmptyTable(value) then
                return "{}\n"
            end
            emitMappingLines(value, 0, lines)
        end
    else
        lines[1] = formatScalar(value)
    end
    return table.concat(lines, "\n") .. "\n"
end

return yaml
