local wm = omniwm

-- Option+Shift+F: pop the focused window out (centered, 50% width, full height).
-- Press again to put it back where it was in the Dwindle layout, including its stack.
-- Replaces the built-in toggleFocusedWindowFloating hotkey (unassigned in settings.luau).

type Nodes = { ConfigDwindleNode }
type Origin = { workspaceId: string, nodes: Nodes }

-- Where each popped-out window came from, by window ID.
local origins: { [string]: Origin } = {}

-- Copies a preorder node list, leaving out one window and any tile or split it empties.
local function without(nodes: { read [number]: ConfigDwindleNode }, id: string): Nodes
    local position = 0

    local function visit(): Nodes
        position += 1
        local node = nodes[position]
        if not node then return {} end

        if node.kind == "leaf" then
            local members: { string } = {}
            local active = 1
            for index, member in node.members do
                if member ~= id then
                    table.insert(members, member)
                    if index == node.active then active = #members end
                end
            end
            if #members == 0 then return {} end
            return { { kind = "leaf", members = members, active = active } :: ConfigDwindleNode }
        end

        local first = visit()
        local second = visit()
        if #first == 0 then return second end
        if #second == 0 then return first end
        local result: Nodes = { { kind = "split", orientation = node.orientation, ratio = node.ratio } }
        table.move(first, 1, #first, #result + 1, result)
        table.move(second, 1, #second, #result + 1, result)
        return result
    end

    return visit()
end

-- Describes splits and stacks, ignoring ratios and which tab is shown.
local function shape(nodes: Nodes): string
    local parts: { string } = {}
    for _, node in nodes do
        table.insert(parts, if node.kind == "leaf" then table.concat(node.members, ",") else node.orientation)
    end
    return table.concat(parts, "|")
end

local function contains(nodes: { read [number]: ConfigDwindleNode }, id: string): boolean
    for _, node in nodes do
        if node.kind == "leaf" and table.find(node.members :: { string }, id) then return true end
    end
    return false
end

local function restored(origin: Origin, current: { read [number]: ConfigDwindleNode }, id: string): Nodes?
    local rest = without(current, id)

    -- Nothing else moved: bring back the exact old layout, keeping the tabs shown now.
    if shape(without(origin.nodes, id)) == shape(rest) then
        local shown: { [string]: boolean } = { [id] = true }
        for _, node in rest do
            if node.kind == "leaf" then shown[node.members[node.active]] = true end
        end
        local result: Nodes = {}
        for _, node in origin.nodes do
            if node.kind == "leaf" then
                local active = node.active
                for index, member in node.members do
                    if shown[member] then active = index end
                    if member == id then break end
                end
                table.insert(result, { kind = "leaf", members = node.members, active = active })
            else
                table.insert(result, node)
            end
        end
        return result
    end

    -- The layout changed meanwhile: rejoin whichever former stack mate is still tiled.
    for _, old in origin.nodes do
        local slot = if old.kind == "leaf" then table.find(old.members :: { string }, id) else nil
        if old.kind == "leaf" and slot then
            for _, mate in old.members do
                for index, node in rest do
                    if node.kind == "leaf" and table.find(node.members :: { string }, mate) then
                        local members = table.clone(node.members :: { string })
                        local at = math.min(slot, #members + 1)
                        table.insert(members, at, id)
                        rest[index] = { kind = "leaf", members = members, active = at }
                        return rest
                    end
                end
            end
        end
    end
    return nil
end

-- Runs once per put-back key press. OmniWM has no event for "window is laid out", so wait
-- 50 ms first. wm.timer can't go below 1 second, hence the sleep.
local function putBack(id: string, origin: Origin)
    wm.launch({ "/bin/sleep", "0.05" }, function(_result: ConfigLaunchResult, ctx: ConfigContext)
        local tree = ctx.dwindle
        if not tree or not contains(tree.nodes, id) then return end
        if tree.workspaceId ~= origin.workspaceId then return end

        local nodes = restored(origin, tree.nodes, id)
        if nodes then
            wm.dispatch("dwindle", "replace", {
                workspaceId = tree.workspaceId,
                revision = tree.revision,
                preselect = tree.preselect,
                nodes = nodes,
            })
        end
    end, { reads = { "dwindle" } })
end

wm.keymap.set("Option+Shift+F", function(ctx: ConfigContext)
    local windows, monitors = ctx.workspaceWindows, ctx.monitors
    if not windows or not monitors then return end

    for _, window in windows do
        if window.id == ctx.windowId then
            if window.floating then
                wm.dispatch("window", "toggle-floating", window.id)
                local origin = origins[window.id]
                origins[window.id] = nil
                if origin then putBack(window.id, origin) end
                return
            end

            for _, monitor in monitors do
                local area = monitor.workingFrame
                if monitor.id == window.monitor and area then
                    origins[window.id] = nil
                    local tree = ctx.dwindle
                    if tree and contains(tree.nodes, window.id) then
                        -- Leaving out no window makes a plain copy.
                        origins[window.id] = { workspaceId = tree.workspaceId, nodes = without(tree.nodes, "") }
                    end

                    local width = area.width * 0.5
                    wm.dispatch("window", "toggle-floating", window.id)
                    wm.dispatch("window", "set-floating-frame", window.id, {
                        x = area.x + (area.width - width) / 2,
                        y = area.y,
                        width = width,
                        height = area.height,
                    })
                end
            end
            return
        end
    end
end, { reads = { "workspaceWindows", "monitors", "frames", "dwindle" }, label = "Pop out centered" })
