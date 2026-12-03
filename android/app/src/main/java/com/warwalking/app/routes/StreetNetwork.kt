package com.warwalking.app.routes

import com.google.gson.JsonParser
import com.warwalking.app.geo.BBox
import com.warwalking.app.geo.Geo
import com.warwalking.app.geo.LatLon
import java.util.PriorityQueue

/** One OSM way as returned by Overpass `out geom`. */
data class OsmWay(
    val id: Long,
    val nodeIds: List<Long>,
    val geometry: List<LatLon>,
    val tags: Map<String, String>,
) {
    val highway: String? get() = tags["highway"]
    /** Street name for turn lists; unnamed footways read as "path". */
    val displayName: String
        get() = tags["name"] ?: tags["ref"] ?: when (highway) {
            "footway", "path", "pedestrian", "steps", "cycleway", "track" -> "path"
            "service" -> "service road"
            else -> "unnamed street"
        }
}

/** An admin area (city) found via Overpass. Overpass area id = 3600000000 + relation id. */
data class OsmArea(val areaId: Long, val name: String, val adminLevel: Int?, val tags: Map<String, String>)

/**
 * A street segment: a piece of one way between two junctions (or way ends).
 * Coverage and routing work on these, so "this block of Elm St" is the unit.
 */
data class StreetSegment(
    val id: String,
    val wayId: Long,
    val name: String,
    val fromNode: Long,
    val toNode: Long,
    val points: List<LatLon>,
    val lengthM: Double,
)

/** Overpass QL builders. Keyless public API; see OverpassClient for usage-policy handling. */
object OverpassQueries {
    /** Walkable ways; excludes motorways, private/no-foot ways, parking aisles/driveways, and mapped sidewalks (they duplicate the street). */
    private const val WALKABLE_FILTER =
        "[\"highway\"~\"^(residential|living_street|pedestrian|footway|path|steps|track|service|unclassified|" +
            "tertiary|tertiary_link|secondary|secondary_link|primary|primary_link|cycleway)$\"]" +
            "[\"access\"!~\"^(private|no)$\"][\"foot\"!~\"^no$\"]" +
            "[\"service\"!~\"^(parking_aisle|driveway|drive-through)$\"]" +
            "[\"footway\"!~\"^(sidewalk|crossing)$\"][\"area\"!=\"yes\"]"

    fun walkableWays(b: BBox): String =
        "[out:json][timeout:90];way$WALKABLE_FILTER(${fmt(b.south)},${fmt(b.west)},${fmt(b.north)},${fmt(b.east)});out geom;"

    fun walkableWaysInArea(areaId: Long): String =
        "[out:json][timeout:180];area(id:$areaId)->.a;way$WALKABLE_FILTER(area.a);out geom;"

    /** Admin areas containing a point (city, county...). */
    fun areasAt(p: LatLon): String =
        "[out:json][timeout:25];is_in(${fmt(p.lat)},${fmt(p.lon)})->.a;" +
            "area.a[\"boundary\"=\"administrative\"][\"admin_level\"~\"^([5-9]|10)$\"][\"name\"];out tags;"

    /** Admin areas by name (case-insensitive exact match). */
    fun areasNamed(name: String): String {
        val safe = name.replace("\\", "").replace("\"", "").replace(Regex("[.^$*+?()\\[\\]{}|]"), "")
        return "[out:json][timeout:25];area[\"boundary\"=\"administrative\"][\"name\"~\"^$safe$\",i]" +
            "[\"admin_level\"~\"^([5-9]|10)$\"];out tags 25;"
    }

    private fun fmt(v: Double) = String.format(java.util.Locale.US, "%.6f", v)
}

object OverpassParser {
    /**
     * Overpass answers some failures (timeout, out of memory) with HTTP 200, a
     * `remark` and no (or partial) elements. Such a reply is never cached:
     * a remark means "try again", and an empty one is not proof of "no streets".
     */
    fun cacheable(json: String): Boolean {
        val root = runCatching { JsonParser.parseString(json).asJsonObject }.getOrNull() ?: return false
        if (root.has("remark")) return false
        return (root.getAsJsonArray("elements")?.size() ?: 0) > 0
    }

    /** The remark of a failed reply that brought no elements at all, else null. */
    fun runtimeError(json: String): String? {
        val root = runCatching { JsonParser.parseString(json).asJsonObject }.getOrNull() ?: return null
        val remark = root.get("remark")?.takeIf { it.isJsonPrimitive }?.asString ?: return null
        return remark.takeIf { (root.getAsJsonArray("elements")?.size() ?: 0) == 0 }
    }

    fun parseWays(json: String): List<OsmWay> {
        val root = JsonParser.parseString(json).asJsonObject
        val elements = root.getAsJsonArray("elements") ?: return emptyList()
        return elements.mapNotNull { el ->
            val o = el.asJsonObject
            if (o.get("type")?.asString != "way") return@mapNotNull null
            val nodes = o.getAsJsonArray("nodes")?.map { it.asLong } ?: return@mapNotNull null
            val geom = o.getAsJsonArray("geometry")?.map { g ->
                if (g.isJsonNull) null else g.asJsonObject.let { LatLon(it.get("lat").asDouble, it.get("lon").asDouble) }
            } ?: return@mapNotNull null
            if (geom.size != nodes.size || geom.any { it == null } || nodes.size < 2) return@mapNotNull null
            val tags = o.getAsJsonObject("tags")?.entrySet()?.associate { it.key to it.value.asString } ?: emptyMap()
            OsmWay(o.get("id").asLong, nodes, geom.map { it!! }, tags)
        }
    }

    fun parseAreas(json: String): List<OsmArea> {
        val root = JsonParser.parseString(json).asJsonObject
        return (root.getAsJsonArray("elements") ?: return emptyList()).mapNotNull { el ->
            val o = el.asJsonObject
            if (o.get("type")?.asString != "area") return@mapNotNull null
            val tags = o.getAsJsonObject("tags")?.entrySet()?.associate { it.key to it.value.asString } ?: emptyMap()
            val name = tags["name"] ?: return@mapNotNull null
            OsmArea(o.get("id").asLong, name, tags["admin_level"]?.toIntOrNull(), tags)
        }.sortedByDescending { it.adminLevel ?: 0 }
    }
}

/** A directed traversal of one segment. */
data class Edge(val segment: Int, val to: Long, val forward: Boolean)

/**
 * The walkable graph: OSM ways split at junctions into [StreetSegment]s.
 * Built once per area, then shared by coverage, routing and city completion.
 */
class StreetNetwork private constructor(
    val segments: List<StreetSegment>,
    val nodes: Map<Long, LatLon>,
    val adjacency: Map<Long, List<Edge>>,
) {
    val totalLengthM: Double = segments.sumOf { it.lengthM }

    fun edgesFrom(node: Long): List<Edge> = adjacency[node] ?: emptyList()

    /** Nearest junction/end node to [p] that has at least one edge. */
    fun nearestNode(p: LatLon): Long? = adjacency.keys.minByOrNull { id -> nodes[id]?.let { Geo.distance(p, it) } ?: Double.MAX_VALUE }

    /** Shortest distances from [start] over segment lengths, with the edge used to arrive at each node. */
    fun dijkstra(start: Long): Pair<Map<Long, Double>, Map<Long, Edge>> {
        val dist = HashMap<Long, Double>()
        val prev = HashMap<Long, Edge>()
        val queue = PriorityQueue<Pair<Long, Double>>(compareBy { it.second })
        dist[start] = 0.0
        queue.add(start to 0.0)
        while (queue.isNotEmpty()) {
            val (u, d) = queue.poll()!!
            if (d > (dist[u] ?: Double.MAX_VALUE)) continue
            for (e in edgesFrom(u)) {
                val nd = d + segments[e.segment].lengthM
                if (nd < (dist[e.to] ?: Double.MAX_VALUE)) {
                    dist[e.to] = nd
                    prev[e.to] = e
                    queue.add(e.to to nd)
                }
            }
        }
        return dist to prev
    }

    /** Segment geometry in travel direction. */
    fun pointsOf(e: Edge): List<LatLon> = segments[e.segment].points.let { if (e.forward) it else it.asReversed() }

    fun fromNodeOf(e: Edge): Long = segments[e.segment].let { if (e.forward) it.fromNode else it.toNode }

    companion object {
        fun build(ways: Collection<OsmWay>): StreetNetwork {
            val unique = ways.distinctBy { it.id }
            // A node is a junction if it is used by more than one way, or twice by one way (loops).
            val uses = HashMap<Long, Int>()
            unique.forEach { w -> w.nodeIds.forEach { uses[it] = (uses[it] ?: 0) + 1 } }
            val segments = ArrayList<StreetSegment>()
            val nodes = HashMap<Long, LatLon>()
            val adjacency = HashMap<Long, MutableList<Edge>>()
            for (w in unique) {
                var start = 0
                for (i in 1 until w.nodeIds.size) {
                    val isEnd = i == w.nodeIds.size - 1
                    if (!isEnd && (uses[w.nodeIds[i]] ?: 0) < 2) continue
                    val pts = w.geometry.subList(start, i + 1).toList()
                    val len = Geo.length(pts)
                    if (len > 0.5) {
                        val from = w.nodeIds[start]
                        val to = w.nodeIds[i]
                        val idx = segments.size
                        segments += StreetSegment("${w.id}:$start-$i", w.id, w.displayName, from, to, pts, len)
                        nodes[from] = pts.first()
                        nodes[to] = pts.last()
                        adjacency.getOrPut(from) { mutableListOf() } += Edge(idx, to, true)
                        val oneWayFoot = w.tags["oneway:foot"] == "yes"
                        if (!oneWayFoot) adjacency.getOrPut(to) { mutableListOf() } += Edge(idx, from, false)
                    }
                    start = i
                }
            }
            return StreetNetwork(segments, nodes, adjacency)
        }
    }
}
