import Foundation

/// Shortest walks on the garden waypoint graph. Unweighted BFS is enough:
/// every edge is a stepping-stone path, not a road with a length cost.
enum GardenPath {
    /// App states the tests ask to route between.
    enum Station: String, CaseIterable, Sendable {
        case roam, chat, radio, focus

        var waypoint: String {
            switch self {
            case .roam: return "wp_center"
            case .chat: return "wp_chair"
            case .radio: return "wp_radio"
            case .focus: return "wp_lounge"
            }
        }
    }

    static func adjacency(waypoints: [String], edges: [(String, String)]) -> [String: [String]] {
        var graph: [String: [String]] = [:]
        for id in waypoints { graph[id] = [] }
        for (a, b) in edges {
            graph[a, default: []].append(b)
            graph[b, default: []].append(a)
        }
        for key in graph.keys {
            graph[key] = Array(Set(graph[key] ?? [])).sorted()
        }
        return graph
    }

    static func reachable(from start: String, graph: [String: [String]]) -> Set<String> {
        var seen: Set<String> = [start]
        var queue = [start]
        while !queue.isEmpty {
            let node = queue.removeFirst()
            for next in graph[node] ?? [] where !seen.contains(next) {
                seen.insert(next)
                queue.append(next)
            }
        }
        return seen
    }

    /// Inclusive path from `start` to `goal`. Empty when either node is missing
    /// or the graph does not connect them.
    static func shortest(from start: String, to goal: String, graph: [String: [String]]) -> [String] {
        if start == goal { return graph[start] == nil ? [] : [start] }
        guard graph[start] != nil, graph[goal] != nil else { return [] }
        var prev: [String: String] = [:]
        var seen: Set<String> = [start]
        var queue = [start]
        while !queue.isEmpty {
            let node = queue.removeFirst()
            for next in graph[node] ?? [] where !seen.contains(next) {
                seen.insert(next)
                prev[next] = node
                if next == goal {
                    var path = [goal]
                    var cursor = goal
                    while let p = prev[cursor] {
                        path.append(p)
                        cursor = p
                    }
                    return path.reversed()
                }
                queue.append(next)
            }
        }
        return []
    }

    static func route(from: Station, to: Station, layout: GardenLayout) -> [String] {
        let graph = adjacency(waypoints: Array(layout.waypoints.keys), edges: layout.edges)
        return shortest(from: from.waypoint, to: to.waypoint, graph: graph)
    }

    /// Nearest waypoint to a world position, used when Vera is standing
    /// between nodes after a seat or a roam pause.
    static func nearestWaypoint(to point: GardenVec3, layout: GardenLayout) -> String? {
        layout.waypoints.values.min { $0.position.distance(to: point) < $1.position.distance(to: point) }?.id
    }
}
