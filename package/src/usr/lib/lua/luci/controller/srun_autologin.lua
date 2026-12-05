module("luci.controller.srun_autologin", package.seeall)

function index()
	if not nixio.fs.access("/etc/config/srun-autologin") then
		return
	end
	entry({"admin", "services", "srun_autologin"}, cbi("srun_autologin"),
		_("校园网自动登录"), 999)
end