local _, ns = ...

ns.presses = {}

-- A binding's body calls this with its keystate.
function InputAddon_Toggle(keystate)
	ns.presses[#ns.presses + 1] = keystate
end
