import Foundation

/// Where software puts itself: what is looked at, how, and what is left out of it. To look at more, add a line here.
struct SystemPlace: Sendable, Equatable {
    enum Look: Sendable, Equatable {
        /// Everything in it: type, size, time, mode, owner. With `hash` also what is in files up to `SystemPlaces.hashed`, so that a file that
        /// was only written again does not count.
        case whole(hash: Bool)
        /// Only what is directly in it, and only whether it is there: for folders where the contents change all the time.
        case names
    }
    /// `~` is the home folder of each person in the VM.
    var path: String
    var look: Look
    /// Names in it that are left out, with `*` and `?`; for `whole` at any depth. Letters count as they are.
    var without: [String] = []
    var why: String
}

/// What is not looked at although it is inside of a place.
struct LeftOut: Sendable, Equatable { var path: String; var why: String }

enum SystemPlaces {
    /// Bytes. Reading a small file costs about as much as asking for its size.
    static let hashed: Int64 = 1 << 20

    static let all: [SystemPlace] = [
        .init(path: "/Applications", look: .whole(hash: false), why: "applications"),
        .init(path: "/Library", look: .whole(hash: false), why: "support files, frameworks, plug-ins of all kinds, helpers"),
        // These come again inside of /Library, for their small files are worth reading.
        .init(path: "/Library/LaunchDaemons", look: .whole(hash: true), why: "services of the system"),
        .init(path: "/Library/LaunchAgents", look: .whole(hash: true), why: "services of every session"),
        .init(path: "/Library/PrivilegedHelperTools", look: .whole(hash: true), why: "helpers that run as root"),
        .init(path: "/Library/Preferences", look: .whole(hash: true), without: apple, why: "settings for all users"),
        .init(path: "/Library/Application Support", look: .whole(hash: false), without: apple + ["ApplePushService", "App Store", "BTServer", "livefsd"], why: "data for all users"),
        .init(path: "/Library/Logs", look: .names, without: apple + ["DiagnosticReports", "CrashReporter", "CreativeCloud", "Alloy", "PowerManagement", "*.log*"], why: "folders of logs are what removals forget; what is in them always changes"),
        .init(path: "/Library/Caches", look: .names, without: apple, why: "the same"),
        .init(path: "/private/etc", look: .whole(hash: true), why: "hosts, sudoers, PAM, shells, pf, newsyslog, paths"),
        .init(path: "/private/var/at", look: .whole(hash: true), why: "cron and at"),
        .init(path: "/usr/local", look: .whole(hash: false), why: "command line tools"),
        .init(path: "/opt", look: .whole(hash: false), why: "command line tools"),
        .init(path: "/private/var/log", look: .names, without: apple + ["*.log*", "*.out*", "*.asl", "asl", "DiagnosticMessages", "powermanagement", "displaypolicy", "module", "CoreDuet", "ppp", "PrivacyPreservingMeasurement", "dm", "mDNSResponder", "apache2", "cups", "uucp"], why: "folders of logs are what removals forget"),
        .init(path: "/private/var/root/Library", look: .names, without: apple, why: "helpers that run as root keep data there"),
        .init(path: "/private/var/root/Library/LaunchAgents", look: .whole(hash: true), why: "services"),
        .init(path: "/private/var/root/Library/Application Support", look: .names, without: apple, why: "the same"),
        .init(path: "/private/var/root/Library/Preferences", look: .names, without: apple + preferences, why: "the same"),
        .init(path: "/System/Volumes/Data", look: .names, without: [".*", "MobileSoftwareUpdate"], why: "folders at the top of the disk"),
        .init(path: "/Users", look: .names, why: "home folders of new users"),
        .init(path: "/Users/Shared", look: .whole(hash: false), why: "data for all users"),

        .init(path: "~", look: .names, without: home, why: "hidden files and folders of command line tools"),
        .init(path: "~/Applications", look: .whole(hash: false), why: "applications of one user"),
        .init(path: "~/Library", look: .names, without: apple + library, why: "folders of applications that keep to no rule"),
        .init(path: "~/Library/LaunchAgents", look: .whole(hash: true), why: "services of the user"),
        .init(path: "~/Library/Application Support", look: .names, without: apple + support, why: "data of applications"),
        .init(path: "~/Library/Preferences", look: .names, without: apple + preferences, why: "settings of applications"),
        .init(path: "~/Library/Containers", look: .names, without: apple, why: "data of applications in a sandbox"),
        .init(path: "~/Library/Group Containers", look: .names, without: apple, why: "the same"),
        .init(path: "~/Library/Application Scripts", look: .names, without: apple + [uuid], why: "the same"),
        .init(path: "~/Library/Caches", look: .names, without: apple + caches, why: "what removals forget"),
        .init(path: "~/Library/Logs", look: .names, without: apple + ["DiagnosticReports", "CrashReporter", "*.log*"], why: "what removals forget"),
        .init(path: "~/Library/HTTPStorages", look: .names, without: apple, why: "what removals forget"),
        .init(path: "~/Library/WebKit", look: .names, without: apple, why: "what removals forget"),
        .init(path: "~/Library/Internet Plug-Ins", look: .names, why: "plug-ins"),
        .init(path: "~/Library/PreferencePanes", look: .names, why: "plug-ins"),
        .init(path: "~/Library/Input Methods", look: .names, why: "plug-ins that see what is typed"),
        .init(path: "~/Library/Services", look: .names, why: "plug-ins"),
        .init(path: "~/Library/Screen Savers", look: .names, why: "plug-ins"),
        .init(path: "~/Library/QuickLook", look: .names, why: "plug-ins"),
        .init(path: "~/Library/Spotlight", look: .names, why: "plug-ins"),
        .init(path: "~/.ssh", look: .whole(hash: true), without: ["known_hosts*"], why: "who may log in"),
    ]

    /// Names that belong to macOS and appear when some part of it is used for the first time.
    static let apple = ["com.apple.*", "group.com.apple.*", "systemgroup.com.apple.*", "*.com.apple.*", ".GlobalPreferences*", "Apple",
                        // Shortcuts had this name before Apple bought it; the second one is of the application TV.
                        "group.is.workflow.*", "is.workflow.*", "group.tvappservices.*"]
    /// A name that macOS made up. In Application Scripts parts of macOS get empty folders like that when they run for the first time: Calculator and
    /// TextEdit did on 27.3.1.
    static let uuid = "????????-????-????-????-????????????"
    /// Settings of macOS without `com.apple`. Seen on macOS 27.4.
    static let preferences = ["ByHost", "ContextStoreAgent.plist", "ScopedBookmarkAgent.plist", "MobileMeAccounts.plist", "mobilemeaccounts.plist", "CommCenter.plist", "knowledge-agent.plist", "loginwindow.plist",
                              "pbs.plist", "diagnostics_agent.plist", "familycircled.plist", "sharedfilelistd.plist", "siriknowledged.plist", "systemsoundserverd.plist", "talagent.plist", "icloudmailagent.plist",
                              "SKGActivityJournal.plist", "UITextInputContextIdentifiers.plist", "TokenBucketRateLimiter.plist", "localizationswitcherd.plist", "mbuseragent.plist", "no_backup", "Avatar Cache Index.plist", "contactsd.plist", "tipsd.plist", "nsurlsessiond.plist", "QuickTimePlayerX.plist", "org.cups.*",
                              // Written on the way to a new file.
                              "*.plist.*"]
    /// Data of macOS that says nothing of Apple in its name.
    static let support = ["AddressBook", "Animoji", "App Store", "AppStore", "Automator", "CallHistoryDB", "CallHistoryTransactions", "CloudDocs", "CrashReporter", "DifferentialPrivacy", "DiskImages", "Dock", "FaceTime",
                          "FileProvider", "Knowledge", "SyncServices", "Xcode", "contactsd", "homeenergyd", "iCloud", "icdd", "identityservicesd", "locationaccessstored", "networkserviceproxy", "stickersd", "tipsd",
                          "transparencyd", "videosubscriptionsd", "default.store*", "ControlCenter", "Siri", "Spotlight", "Translation", "Photos", "MobileSync", "familycircled", "CoreParsec", "PrivateCloudCompute*",
                          "Music", "Categories", "IntelligenceFlow",
                          // The application News on 14.6.1.
                          "summary-events"]
    /// Folders in the Library of a user that macOS makes when a part of it, or one of its applications, runs for the first time: seen after all of them had
    /// been opened. Those where other software puts things, such as Fonts, Services or Workflows, are not here.
    static let library = ["Accessibility", "Accounts", "AppleMediaServices", "Assistant", "Assistants", "Autosave Information", "Biome", "Calendars", "CallServices", "CloudStorage", "Contacts", "ContainerManager",
                          "Cookies", "CoreFollowUp", "DES", "Daemon Containers", "DataAccess", "DataDeliveryServices", "DoNotDisturb", "DuetExpertCenter", "Favorites", "Finance", "FinanceBackup", "FontCollections",
                          "FrontBoard", "GameKit", "Group%20Containers", "GroupContainersAlias", "HomeKit", "IdentityServices", "IntelligencePlatform", "Intents", "KeyboardServices", "Keychains", "LanguageModeling", "LockdownMode", "Mail",
                          "MediaAnalysis", "Messages", "Metadata", "Mobile Documents", "News", "PPM", "Passes", "PersonalizationPortrait", "Photos", "PrivateCloudCompute", "Reminders", "ResponseKit", "Safari",
                          "SafariSafeBrowsing", "SafariSandboxBroker", "Saved Application State", "Saved Searches", "Sharing", "Shortcuts", "Speech", "Staging", "StatusKit", "Stickers", "Suggestions",
                          "SyncedPreferences", "Translation", "Trial", "UnifiedAssetFramework", "Weather", "homeenergyd", "iTunes", "studentd"]
    /// What the shell and macOS leave there.
    static let home = [".CFUserTextEncoding", ".Trash", ".cups", ".bash_history", ".bash_sessions", ".zsh_history*", ".zsh_sessions", ".lesshst", ".viminfo*", ".python_history", ".zcompdump*"]
    static let caches = ["CloudKit", "FamilyCircle", "GeoServices", "PassKit", "SentryCrash", "ConfigurationProfiles", "familycircled", "askpermissiond", "chronod", "storekitagent*", "*.db*", "Maps", "GameKit", "SiriTTS",
                         "ARFileCache", "Animoji", "JetPackCache", "JetPackResourceBundles", "LSMImageCache", "SharedImageCache", "TrickPlay", "features_config", "menkaure.enabled", "tvapp_bag"]

    /// Everywhere.
    static let names: Set<String> = [".DS_Store", ".localized", ".TemporaryItems", ".Trashes", ".fseventsd"]

    static let leftOut: [LeftOut] = [
        .init(path: "/Library/Apple", why: "macOS updates its protection there by itself"),
        .init(path: "/Library/AutoBugCapture", why: "diagnosis of macOS"),
        .init(path: "/Library/Bluetooth", why: "database of macOS"),
        .init(path: "/Library/Catacomb", why: "database of macOS"),
        .init(path: "/Library/ColorSync/Profiles/Displays", why: "macOS makes a profile there for each display it has seen"),
        .init(path: "/Library/CoreAnalytics", why: "statistics of macOS"),
        .init(path: "/Library/DirectoryServices", why: "written by macOS"),
        .init(path: "/Library/Extensions/.staging", why: "temporary"),
        .init(path: "/Library/InstallerSandboxes", why: "temporary folders of installers"),
        .init(path: "/Library/KernelCollections", why: "built by macOS from the kernel extensions, which are looked at"),
        .init(path: "/Library/Keychains", why: "databases; certificates are asked for by themselves"),
        .init(path: "/Library/Managed Preferences", why: "made from profiles, which are asked for by themselves"),
        .init(path: "/Library/OSAnalytics", why: "statistics of macOS"),
        .init(path: "/Library/Printers/InstalledPrinters.plist", why: "written by macOS when it looks for printers"),
        .init(path: "/Library/Preferences/SystemConfiguration", why: "network settings are asked for by themselves"),
        .init(path: "/Library/Preferences/OpenDirectory", why: "written by macOS"),
        .init(path: "/Library/Receipts", why: "history of installations; packages are asked for by themselves"),
        .init(path: "/Library/StagedDriverExtensions", why: "copies made by macOS"),
        .init(path: "/Library/StagedExtensions", why: "copies made by macOS"),
        .init(path: "/Library/SystemExtensions", why: "copies made by macOS; the extensions are asked for by themselves"),
        .init(path: "/Library/SystemMigration", why: "written by updates of macOS"),
        .init(path: "/Library/Trial", why: "experiments of Apple"),
        .init(path: "/Library/Updates", why: "updates that wait"),
        .init(path: "/Library/Application Support/CrashReporter", why: "diagnosis of macOS"),
        .init(path: "/Users/Shared/.betamigrated", why: "a mark of macOS for itself"),
        .init(path: "/private/var/at/tmp", why: "temporary"),
        .init(path: "/private/etc/cups", why: "the printing system writes its settings again and again"),
        .init(path: "/private/etc/passwd", why: "users are asked for by themselves"),
        .init(path: "/private/etc/master.passwd", why: "users are asked for by themselves"),
        .init(path: "/private/etc/group", why: "groups are asked for by themselves"),
        .init(path: "/private/etc/krb5.keytab", why: "made by macOS for each machine"),
        .init(path: "/private/etc/bootpd.plist", why: "written by macOS when it shares its network"),
        .init(path: "/private/etc/localtime", why: "the time zone, which macOS may find by itself"),
    ]

    /// Places that are not looked at at all. For people: the guide tells the same.
    static let notLookedAt: [LeftOut] = [
        .init(path: "~/Desktop, ~/Documents, ~/Downloads", why: "macOS would ask the user whether the guest tools may look there; an installer has nothing to do there"),
        .init(path: "/tmp, /private/var/folders", why: "temporary files of everybody"),
        .init(path: "/System, /usr without local, /bin, /sbin", why: "sealed by macOS: nothing can be put there"),
        .init(path: "/private/var/db", why: "databases of macOS, which appear one by one as parts of it are used"),
        .init(path: "/Volumes", why: "other disks"),
    ]
}
