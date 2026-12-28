import XCTest
@testable import Modelo

/// The bundled MCP catalog (#52): honest categories, a launchable command per entry,
/// and configs that remember the entry they came from.
final class MCPCatalogTests: XCTestCase {
    private let entries = BundledMCPCatalog.entries

    func test_entries_haveUniqueIDs_andACommand() {
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count, "duplicate catalog id")
        for entry in entries {
            XCTAssertFalse(entry.command.isEmpty, entry.id)
            XCTAssertFalse(entry.summary.isEmpty, entry.id)
            XCTAssertNotNil(entry.category, "\(entry.id): bundled entries need a category")
        }
    }

    /// Notion, Slack and the rest were all filed under Dev.
    func test_businessTools_areNotFiledUnderDev() {
        let category = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.category) })
        XCTAssertEqual(category["notion"], .productivity)
        XCTAssertEqual(category["linear"], .productivity)
        XCTAssertEqual(category["slack"], .comms)
        XCTAssertEqual(category["hubspot"], .crm)
        XCTAssertEqual(category["huggingface"], .ai)
    }

    func test_devToolingAdditions_arePresent() {
        let ids = Set(entries.map(\.id))
        for id in ["postgres", "sqlite", "docker", "sentry", "chrome-devtools", "brave-search"] {
            XCTAssertTrue(ids.contains(id), "missing \(id)")
        }
    }

    /// A model with write access to a production database is one tool call from trouble.
    func test_postgres_defaultsToReadOnly() throws {
        let postgres = try XCTUnwrap(entries.first { $0.id == "postgres" })
        XCTAssertTrue(postgres.arguments.contains("--access-mode=restricted"))
        XCTAssertEqual(postgres.setup, .needsKey(envs: ["DATABASE_URI"]))
    }

    func test_makeConfig_recordsTheEntry_andSeedsRequiredKeys() throws {
        let brave = try XCTUnwrap(entries.first { $0.id == "brave-search" })
        let config = brave.makeConfig()
        XCTAssertEqual(config.catalogID, "brave-search")
        XCTAssertEqual(config.env, ["BRAVE_API_KEY": ""])
        XCTAssertFalse(config.isEnabled, "catalog servers are added off until configured")
    }

    func test_configSavedBeforeCatalogID_stillDecodes() throws {
        let json = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Git","command":"uvx","arguments":["mcp-server-git"],"env":{},"isEnabled":true}]"#
        let configs = try JSONDecoder().decode([MCPServerConfig].self, from: Data(json.utf8))
        XCTAssertEqual(configs.first?.name, "Git")
        XCTAssertNil(configs.first?.catalogID)
    }

    func test_catalogID_roundTrips() throws {
        let config = MCPServerConfig(name: "x", catalogID: "github")
        let decoded = try JSONDecoder().decode(MCPServerConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded.catalogID, "github")
    }

    func test_search_matchesCategoryName() {
        let hits = entries.filter { $0.searchText.contains("crm") }.map(\.id)
        XCTAssertEqual(hits, ["hubspot"])
    }
}
