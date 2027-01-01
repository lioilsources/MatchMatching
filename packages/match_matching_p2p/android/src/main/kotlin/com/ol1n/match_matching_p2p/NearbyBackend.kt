package com.ol1n.match_matching_p2p

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.net.wifi.WifiManager
import android.os.Build
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.google.android.gms.nearby.Nearby
import com.google.android.gms.nearby.connection.AdvertisingOptions
import com.google.android.gms.nearby.connection.ConnectionInfo
import com.google.android.gms.nearby.connection.ConnectionLifecycleCallback
import com.google.android.gms.nearby.connection.ConnectionResolution
import com.google.android.gms.nearby.connection.ConnectionsStatusCodes
import com.google.android.gms.nearby.connection.DiscoveredEndpointInfo
import com.google.android.gms.nearby.connection.DiscoveryOptions
import com.google.android.gms.nearby.connection.EndpointDiscoveryCallback
import com.google.android.gms.nearby.connection.Payload
import com.google.android.gms.nearby.connection.PayloadCallback
import com.google.android.gms.nearby.connection.PayloadTransferUpdate
import com.google.android.gms.nearby.connection.Strategy
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Dumb pipe over Google Nearby Connections (P2P_STAR) — true P2P, works with
 * no router (Bluetooth + Wi-Fi Direct under the hood). Ported from
 * doodlebugs' DoodlebugsNearby.java: auto-accept both directions, all
 * failures surfaced as events (Nearby fails silently on missing permissions
 * — the explicit failure listeners below were that lesson).
 *
 * Zero decision logic here; retries/elections live in the Dart orchestrator.
 * Also hosts the MulticastLock the LAN backend needs on Android.
 */
class NearbyBackend : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    companion object {
        const val SERVICE_ID = "matchmatching"
        const val PERMISSION_REQUEST_CODE = 4747
    }

    private lateinit var context: Context
    private var activity: Activity? = null
    private var methods: MethodChannel? = null
    private var eventSink: EventChannel.EventSink? = null
    private val pendingEvents = mutableListOf<Map<String, Any?>>()

    /** The advertised "beacon": JSON string carried as the endpoint name. */
    private var endpointName: String = ""
    private var permissionResult: MethodChannel.Result? = null
    private var multicastLock: WifiManager.MulticastLock? = null

    // ------------------------------------------------------------- plumbing

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, "mm/nearby")
        methods?.setMethodCallHandler(this)
        EventChannel(binding.binaryMessenger, "mm/nearby/events").setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methods?.setMethodCallHandler(null)
        stopAll()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        binding.addRequestPermissionsResultListener { code, _, grants ->
            if (code != PERMISSION_REQUEST_CODE) return@addRequestPermissionsResultListener false
            val granted = grants.isNotEmpty() &&
                grants.all { it == PackageManager.PERMISSION_GRANTED }
            emit(mapOf("event" to "native", "text" to "permissions result: granted=$granted"))
            permissionResult?.success(granted)
            permissionResult = null
            true
        }
    }

    override fun onDetachedFromActivity() { activity = null }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        onAttachedToActivity(binding)
    }
    override fun onDetachedFromActivityForConfigChanges() { activity = null }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        eventSink = sink
        pendingEvents.forEach { sink.success(it) }
        pendingEvents.clear()
    }

    override fun onCancel(arguments: Any?) { eventSink = null }

    private fun emit(event: Map<String, Any?>) {
        activity?.runOnUiThread {
            eventSink?.success(event) ?: pendingEvents.add(event)
        } ?: run { pendingEvents.add(event) }
    }

    // ------------------------------------------------------------- methods

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "ensurePermissions" -> ensurePermissions(result)
            "initialize" -> { result.success(null) }
            "startAdvertising" -> {
                endpointName = call.argument<String>("endpointName") ?: ""
                startAdvertising(); result.success(null)
            }
            "stopAdvertising" -> {
                Nearby.getConnectionsClient(context).stopAdvertising()
                emit(mapOf("event" to "native", "text" to "Nearby advertising stopped"))
                result.success(null)
            }
            "startBrowsing" -> { startDiscovery(); result.success(null) }
            "stopBrowsing" -> {
                Nearby.getConnectionsClient(context).stopDiscovery()
                emit(mapOf("event" to "native", "text" to "Nearby discovery stopped"))
                result.success(null)
            }
            "connect" -> {
                connect(call.argument<String>("peerId") ?: ""); result.success(null)
            }
            "disconnect" -> {
                val peerId = call.argument<String>("peerId") ?: ""
                Nearby.getConnectionsClient(context).disconnectFromEndpoint(peerId)
                emit(mapOf("event" to "peerDisconnected", "peerId" to peerId,
                    "reason" to "local disconnect"))
                result.success(null)
            }
            "sendTo" -> {
                sendTo(call.argument<String>("peerId") ?: "",
                    call.argument<ByteArray>("data") ?: ByteArray(0))
                result.success(null)
            }
            "stopAll" -> { stopAll(); result.success(null) }
            "acquireMulticastLock" -> { acquireMulticastLock(); result.success(null) }
            "releaseMulticastLock" -> { releaseMulticastLock(); result.success(null) }
            else -> result.notImplemented()
        }
    }

    // ------------------------------------------------------- permissions

    private fun requiredPermissions(): Array<String> = when {
        Build.VERSION.SDK_INT >= 33 -> arrayOf(
            Manifest.permission.BLUETOOTH_SCAN,
            Manifest.permission.BLUETOOTH_ADVERTISE,
            Manifest.permission.BLUETOOTH_CONNECT,
            Manifest.permission.NEARBY_WIFI_DEVICES,
        )
        Build.VERSION.SDK_INT >= 31 -> arrayOf(
            Manifest.permission.BLUETOOTH_SCAN,
            Manifest.permission.BLUETOOTH_ADVERTISE,
            Manifest.permission.BLUETOOTH_CONNECT,
            Manifest.permission.ACCESS_FINE_LOCATION,
        )
        else -> arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
    }

    private fun ensurePermissions(result: MethodChannel.Result) {
        val missing = requiredPermissions().filter {
            ContextCompat.checkSelfPermission(context, it) != PackageManager.PERMISSION_GRANTED
        }
        emit(mapOf("event" to "native",
            "text" to "permissions check (SDK ${Build.VERSION.SDK_INT}): " +
                if (missing.isEmpty()) "all granted" else "missing $missing"))
        if (missing.isEmpty()) { result.success(true); return }
        val act = activity
        if (act == null) { result.success(false); return }
        permissionResult = result
        ActivityCompat.requestPermissions(act, missing.toTypedArray(), PERMISSION_REQUEST_CODE)
    }

    // ------------------------------------------------------------- nearby

    private val payloadCallback = object : PayloadCallback() {
        override fun onPayloadReceived(endpointId: String, payload: Payload) {
            val bytes = payload.asBytes() ?: return
            emit(mapOf("event" to "data", "peerId" to endpointId, "data" to bytes))
        }
        override fun onPayloadTransferUpdate(endpointId: String, update: PayloadTransferUpdate) {}
    }

    private val connectionCallback = object : ConnectionLifecycleCallback() {
        override fun onConnectionInitiated(endpointId: String, info: ConnectionInfo) {
            emit(mapOf("event" to "native",
                "text" to "Nearby connection initiated by ${info.endpointName} " +
                    "(incoming=${info.isIncomingConnection}) — auto-accepting"))
            Nearby.getConnectionsClient(context)
                .acceptConnection(endpointId, payloadCallback)
                .addOnFailureListener { e ->
                    emit(mapOf("event" to "error", "operation" to "accept",
                        "message" to (e.message ?: "$e")))
                }
        }

        override fun onConnectionResult(endpointId: String, result: ConnectionResolution) {
            when (result.status.statusCode) {
                ConnectionsStatusCodes.STATUS_OK ->
                    emit(mapOf("event" to "peerConnected", "peerId" to endpointId))
                else ->
                    emit(mapOf("event" to "error", "operation" to "connect",
                        "message" to "$endpointId: status ${result.status.statusCode}"))
            }
        }

        override fun onDisconnected(endpointId: String) {
            emit(mapOf("event" to "peerDisconnected", "peerId" to endpointId,
                "reason" to "nearby onDisconnected"))
        }
    }

    private fun startAdvertising() {
        // A second startAdvertising() fails with STATUS_ALREADY_ADVERTISING, so
        // a changed endpoint name (member count, lock) needs a restart.
        Nearby.getConnectionsClient(context).stopAdvertising()
        Nearby.getConnectionsClient(context).startAdvertising(
            endpointName,
            SERVICE_ID,
            connectionCallback,
            AdvertisingOptions.Builder().setStrategy(Strategy.P2P_STAR).build(),
        ).addOnSuccessListener {
            emit(mapOf("event" to "native", "text" to "Nearby advertising: $endpointName"))
        }.addOnFailureListener { e ->
            emit(mapOf("event" to "error", "operation" to "advertise",
                "message" to (e.message ?: "$e")))
        }
    }

    private fun startDiscovery() {
        Nearby.getConnectionsClient(context).stopDiscovery()
        Nearby.getConnectionsClient(context).startDiscovery(
            SERVICE_ID,
            object : EndpointDiscoveryCallback() {
                override fun onEndpointFound(endpointId: String, info: DiscoveredEndpointInfo) {
                    emit(mapOf("event" to "peerFound", "peerId" to endpointId,
                        "endpointName" to info.endpointName))
                }
                override fun onEndpointLost(endpointId: String) {
                    emit(mapOf("event" to "peerLost", "peerId" to endpointId))
                }
            },
            DiscoveryOptions.Builder().setStrategy(Strategy.P2P_STAR).build(),
        ).addOnSuccessListener {
            emit(mapOf("event" to "native", "text" to "Nearby discovering"))
        }.addOnFailureListener { e ->
            emit(mapOf("event" to "error", "operation" to "browse",
                "message" to (e.message ?: "$e")))
        }
    }

    private fun connect(peerId: String) {
        emit(mapOf("event" to "native", "text" to "Nearby requesting connection to $peerId"))
        Nearby.getConnectionsClient(context)
            .requestConnection("client", peerId, connectionCallback)
            .addOnFailureListener { e ->
                emit(mapOf("event" to "error", "operation" to "connect",
                    "message" to "$peerId: ${e.message ?: e}"))
            }
    }

    private fun sendTo(peerId: String, data: ByteArray) {
        Nearby.getConnectionsClient(context)
            .sendPayload(peerId, Payload.fromBytes(data))
            .addOnFailureListener { e ->
                emit(mapOf("event" to "error", "operation" to "send",
                    "message" to "$peerId: ${e.message ?: e}"))
            }
    }

    private fun stopAll() {
        val client = Nearby.getConnectionsClient(context)
        client.stopAdvertising()
        client.stopDiscovery()
        client.stopAllEndpoints()
        releaseMulticastLock()
    }

    // ------------------------------------------------- multicast lock (LAN)

    private fun acquireMulticastLock() {
        if (multicastLock?.isHeld == true) return
        val wifi = context.applicationContext
            .getSystemService(Context.WIFI_SERVICE) as WifiManager
        multicastLock = wifi.createMulticastLock("matchmatching").apply {
            setReferenceCounted(false)
            acquire()
        }
        emit(mapOf("event" to "native", "text" to "MulticastLock acquired"))
    }

    private fun releaseMulticastLock() {
        if (multicastLock?.isHeld == true) {
            multicastLock?.release()
            emit(mapOf("event" to "native", "text" to "MulticastLock released"))
        }
        multicastLock = null
    }
}
