# Adds a FlowFinderKit.framework target to CoverFlowFinder's project: every app
# source except the @main + Sparkle glue, linking SevenZipKit, Sparkle dropped.
# Reset-safe: refuses if the target exists (git checkout the pbxproj to re-run).
#   GEM_HOME/GEM_PATH=~/.gem/ruby/2.6.0 ruby add_flowfinderkit.rb <path-to-.xcodeproj>
require "xcodeproj"

PROJ_PATH = ARGV[0] || abort("usage: add_flowfinderkit.rb <FlowFinder.xcodeproj>")
EXCLUDE   = %w[FlowFinderApp.swift CheckForUpdatesView.swift CheckForUpdatesViewModel.swift]
KIT       = "FlowFinderKit"

proj = Xcodeproj::Project.open(PROJ_PATH)
abort("#{KIT} target already exists — git checkout the pbxproj first") if proj.targets.any? { |t| t.name == KIT }
app = proj.targets.find { |t| t.name == "FlowFinder" } || abort("no FlowFinder app target")

fw = proj.new_target(:framework, KIT, :osx, "15.0")

# Compile the same files the app does, minus app-only/Sparkle glue.
added = 0
app.source_build_phase.files.each do |bf|
  ref = bf.file_ref or next
  next if EXCLUDE.include?(bf.display_name)
  fw.source_build_phase.add_file_reference(ref)
  added += 1
end

fw.build_configurations.each do |c|
  bs = c.build_settings
  bs["SWIFT_VERSION"]               = "5.0"
  bs["MACOSX_DEPLOYMENT_TARGET"]    = "15.0"
  bs["PRODUCT_NAME"]                = KIT
  bs["PRODUCT_BUNDLE_IDENTIFIER"]   = "com.flowfinder.kit"
  bs["DEFINES_MODULE"]              = "YES"
  bs["GENERATE_INFOPLIST_FILE"]     = "YES"
  bs["MARKETING_VERSION"]           = "1.0"
  bs["CURRENT_PROJECT_VERSION"]     = "1"
  bs["DYLIB_INSTALL_NAME_BASE"]     = "@rpath"
  bs["SKIP_INSTALL"]                = "YES"
  bs["ONLY_ACTIVE_ARCH"]            = "YES"
  # Injected into Finder under ammonia, not distributed: ad-hoc sign, no hardened runtime.
  bs["CODE_SIGN_STYLE"]             = "Manual"
  bs["CODE_SIGN_IDENTITY"]          = "-"
  bs["CODE_SIGNING_REQUIRED"]       = "NO"
  bs["CODE_SIGNING_ALLOWED"]        = "NO"
  bs["ENABLE_HARDENED_RUNTIME"]     = "NO"
  bs["DEVELOPMENT_TEAM"]            = ""
end

# Link SevenZipKit exactly as the app does (cross-project reference proxy + target dependency).
szk_bf = app.frameworks_build_phase.files.find { |f| f.display_name == "SevenZipKit.framework" } \
  || abort("app does not link SevenZipKit.framework")
fw.frameworks_build_phase.add_file_reference(szk_bf.file_ref)

app_dep = app.dependencies.find { |d| d.display_name == "SevenZipKit" } || abort("no SevenZipKit dependency on app")
proxy = proj.new(Xcodeproj::Project::Object::PBXContainerItemProxy)
proxy.container_portal         = app_dep.target_proxy.container_portal
proxy.proxy_type               = app_dep.target_proxy.proxy_type
proxy.remote_global_id_string  = app_dep.target_proxy.remote_global_id_string
proxy.remote_info              = "SevenZipKit"
dep = proj.new(Xcodeproj::Project::Object::PBXTargetDependency)
dep.name         = "SevenZipKit"
dep.target_proxy = proxy
fw.dependencies << dep

proj.save
puts "#{KIT} added: #{added} sources, links SevenZipKit, Sparkle dropped."
