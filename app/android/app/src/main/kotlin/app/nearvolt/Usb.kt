package app.nearvolt

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbAccessory
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager
import android.os.ParcelFileDescriptor
import android.system.Os
import android.system.OsConstants
import androidx.core.content.ContextCompat
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

private typealias Transfer = (buffer: ByteArray, offset: Int, length: Int) -> Int

/**
 * Phone-to-phone USB through Android Open Accessory. The phone powering the
 * cable (the USB host) switches the other phone into accessory mode; then each
 * side pumps the cable through a socket pair whose other end the engine owns,
 * and the engine multiplexes its streams over it.
 *
 * Android asks once on each phone to open Nearvolt for the cable; the host also
 * asks for access to the other phone each time it is plugged in.
 */
class Usb(private val context: Context, private val emit: (PlatformEvent) -> Unit) {
    private val manager = context.getSystemService(UsbManager::class.java)
    private var watching = false

    @Volatile
    private var link: Pump? = null

    /** Devices already asked about or switched, so the same cable isn't asked about every moment. */
    private val tried = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

    /**
     * Whether a phone found on the cable may be asked about (Android's permission) and switched.
     * Off while only watching, so nothing pops up on the home screen; the USB screen turns it on.
     */
    @Volatile
    private var prompting = false

    /** The phone last reported as being on the cable, to say it once and to say when it has gone. */
    @Volatile
    private var seen: String? = null

    /** The other phone's name, learned before it reappears in accessory mode. */
    @Volatile
    private var peerName: String? = null

    private val events = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = handle(intent)
    }

    /**
     * Starts noticing cables. A cable plugged in later is not announced to an app that is already
     * running (Android tells only the screen named in the manifest), so what is plugged in is
     * looked at again every moment, and each phone found is asked about once.
     */
    fun watch() {
        guarded { scan() }
        if (watching) return
        watching = true
        val filter = IntentFilter().apply {
            addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED)
            addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
            addAction(UsbManager.ACTION_USB_ACCESSORY_DETACHED)
            addAction(PERMISSION)
        }
        ContextCompat.registerReceiver(context, events, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
        thread(name = "usb-watch", isDaemon = true) {
            while (watching) {
                Thread.sleep(SCAN_EVERY_MS)
                if (watching && link == null) guarded { scan() }
            }
        }
    }

    /** Looks at what is plugged in right now. */
    private fun scan() {
        val devices = manager.deviceList.values
        // A device that has gone, or a cable that was replugged, is looked at afresh.
        val names = devices.map { it.deviceName }.toSet()
        tried.removeIf { it != ASK_ACCESSORY && it.substringAfter(':') !in names }
        val accessories = manager.accessoryList.orEmpty().filter { it.manufacturer == IDENTITY[0] && it.model == IDENTITY[1] }
        if (accessories.isEmpty()) tried.remove(ASK_ACCESSORY)
        accessories.forEach(::onAccessory)
        devices.forEach { onDevice(it, ask = true) }
        // Say when a phone is on the cable (without asking anything), and when it is gone.
        val phone = devices.firstOrNull { isPhone(it) }
        when {
            link != null -> Unit
            phone != null -> noteSeen(phone.productName ?: "a phone")
            accessories.isNotEmpty() -> noteSeen("a phone")
            else -> noteGone()
        }
    }

    private fun noteSeen(name: String) {
        if (seen == name) return
        seen = name
        AppLog.write("usb", "$name is on the cable")
        emit(PlatformEvent(PlatformEventKind.USB_SEEN, name = name))
    }

    private fun noteGone() {
        if (seen == null) return
        seen = null
        AppLog.write("usb", "nothing is on the cable any more")
        emit(PlatformEvent(PlatformEventKind.USB_GONE))
    }

    /** The USB screen is open (or closed): from now on a phone on the cable may be asked about. */
    fun prompt(on: Boolean) {
        prompting = on
        if (on) guarded { scan() }
    }

    private fun isPhone(device: UsbDevice) = (device.vendorId == GOOGLE && device.productId in ACCESSORY_PRODUCTS) || looksLikePhone(device)

    fun close() {
        if (watching) context.unregisterReceiver(events)
        watching = false
        link?.close()
    }

    /** Attach, detach and permission broadcasts, and the activity opened for a cable. */
    fun handle(intent: Intent) = guarded {
        when (intent.action) {
            UsbManager.ACTION_USB_ACCESSORY_ATTACHED -> intent.parcelable<UsbAccessory>(UsbManager.EXTRA_ACCESSORY)?.let(::onAccessory)
            UsbManager.ACTION_USB_DEVICE_ATTACHED -> intent.parcelable<UsbDevice>(UsbManager.EXTRA_DEVICE)?.let { onDevice(it, ask = false) }
            UsbManager.ACTION_USB_ACCESSORY_DETACHED -> link?.takeIf { it.key == ACCESSORY }?.close()
            UsbManager.ACTION_USB_DEVICE_DETACHED -> {
                val name = intent.parcelable<UsbDevice>(UsbManager.EXTRA_DEVICE)?.deviceName
                link?.takeIf { it.key == name }?.close()
            }
            PERMISSION -> if (intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)) {
                intent.parcelable<UsbAccessory>(UsbManager.EXTRA_ACCESSORY)?.let(::onAccessory)
                intent.parcelable<UsbDevice>(UsbManager.EXTRA_DEVICE)?.let { onDevice(it, ask = false) }
            }
        }
    }

    /** This phone is the accessory: the other phone switched it over. */
    private fun onAccessory(accessory: UsbAccessory) {
        if (link != null || accessory.manufacturer != IDENTITY[0] || accessory.model != IDENTITY[1]) return
        if (!manager.hasPermission(accessory)) {
            // Android's own question about this accessory is the one that matters; ours only on the USB screen.
            if (prompting && tried.add(ASK_ACCESSORY)) {
                AppLog.write("usb", "the other phone switched this one to accessory mode; asking Android for access")
                manager.requestPermission(accessory, permissionIntent())
            }
            return
        }
        val file = manager.openAccessory(accessory) ?: return
        val input = FileInputStream(file.fileDescriptor)
        val output = FileOutputStream(file.fileDescriptor)
        start(
            Pump(
                key = ACCESSORY,
                readBuffer = ACCESSORY_READ,
                read = input::read,
                write = { buffer, offset, length -> output.write(buffer, offset, length).let { length } },
                release = file::close,
            ),
            host = false,
            name = null,
        )
    }

    /**
     * This phone is the host. A phone in accessory mode gets access through the
     * manifest's device filter when Android opens the app for it, so only a
     * device found at startup asks here.
     */
    private fun onDevice(device: UsbDevice, ask: Boolean) {
        if (link != null) return
        val accessory = device.vendorId == GOOGLE && device.productId in ACCESSORY_PRODUCTS
        if (!accessory && !looksLikePhone(device)) return
        // Nothing is asked or switched unless the USB screen is open: a phone on the cable is just noted.
        if (!prompting && !accessory) return
        if (!manager.hasPermission(device)) {
            // Asked once: Android keeps one question on screen, and repeating it only stacks them.
            if (prompting && (ask || !accessory) && tried.add("ask:${device.deviceName}")) {
                AppLog.write("usb", "found ${device.productName ?: "a device"} on the cable; asking Android for access")
                manager.requestPermission(device, permissionIntent())
            }
            return
        }
        if (!tried.add("open:${device.deviceName}")) return
        AppLog.write("usb", "${device.productName ?: "a device"}: ${if (accessory) "opening the cable" else "switching it to accessory mode"}")
        if (accessory) openAccessory(device) else thread(name = "usb-switch") { guarded { switchToAccessory(device) } }
    }

    /** A cable that misbehaves, or a device Android won't open, is logged and left alone. */
    private inline fun guarded(block: () -> Unit) {
        try {
            block()
        } catch (e: Exception) {
            AppLog.error("usb", e)
        }
    }

    private fun switchToAccessory(device: UsbDevice) {
        val connection = manager.openDevice(device) ?: return
        try {
            val version = ByteArray(2)
            val read = connection.controlTransfer(VENDOR_IN, AOA_GET_PROTOCOL, 0, 0, version, version.size, TIMEOUT_MS)
            val protocol = (version[0].toInt() and 0xFF) or ((version[1].toInt() and 0xFF) shl 8)
            AppLog.write("usb", "${device.productName}: accessory protocol ${if (read == 2) protocol else "not supported"}")
            if (read != 2 || protocol < 1) return
            IDENTITY.forEachIndexed { index, text ->
                val bytes = "$text\u0000".toByteArray()
                connection.controlTransfer(VENDOR_OUT, AOA_SEND_STRING, 0, index, bytes, bytes.size, TIMEOUT_MS)
            }
            peerName = device.productName
            connection.controlTransfer(VENDOR_OUT, AOA_START, 0, 0, null, 0, TIMEOUT_MS)
        } finally {
            connection.close()
        }
    }

    private fun openAccessory(device: UsbDevice) {
        val connection = manager.openDevice(device) ?: return
        val face = device.getInterface(0)
        val bulk = (0 until face.endpointCount).map(face::getEndpoint).filter { it.type == UsbConstants.USB_ENDPOINT_XFER_BULK }
        val input = bulk.firstOrNull { it.direction == UsbConstants.USB_DIR_IN }
        val output = bulk.firstOrNull { it.direction == UsbConstants.USB_DIR_OUT }
        if (input == null || output == null || !connection.claimInterface(face, true)) {
            connection.close()
            return
        }
        // The packet size says which speed the two phones agreed on: 64, 512 or 1024 bytes.
        AppLog.write("usb", "link speed: ${speedName(input.maxPacketSize)} (bulk packets of ${input.maxPacketSize} bytes)")
        fun checked(n: Int) = if (n < 0) throw IOException("the USB cable was disconnected") else n
        start(
            Pump(
                key = device.deviceName,
                readBuffer = HOST_READ,
                read = { buffer, offset, length -> checked(connection.bulkTransfer(input, buffer, offset, length, 0)) },
                write = { buffer, offset, length -> checked(connection.bulkTransfer(output, buffer, offset, length, 0)) },
                release = {
                    connection.releaseInterface(face)
                    connection.close()
                },
            ),
            host = true,
            name = peerName ?: device.productName,
        )
    }

    private fun start(pump: Pump, host: Boolean, name: String?) {
        AppLog.write("usb", "connected as ${if (host) "host" else "accessory"} to ${name ?: "a phone"}")
        link = pump
        emit(PlatformEvent(PlatformEventKind.USB_CONNECTED, name = name, fd = pump.engineFd.toLong(), host = host))
        pump.begin()
    }

    private fun permissionIntent(): PendingIntent = PendingIntent.getBroadcast(
        context,
        0,
        Intent(PERMISSION).setPackage(context.packageName),
        PendingIntent.FLAG_MUTABLE,
    )

    /**
     * Copies between the cable and a socket pair, on two threads. The engine owns
     * the other end of the pair; either side closing ends the link.
     */
    private inner class Pump(
        val key: String,
        private val readBuffer: Int,
        private val read: Transfer,
        private val write: Transfer,
        private val release: () -> Unit,
    ) {
        private val closed = AtomicBoolean(false)
        private val socket: ParcelFileDescriptor
        val engineFd: Int

        init {
            val (ours, engines) = ParcelFileDescriptor.createSocketPair()
            socket = ours
            engineFd = engines.detachFd()
        }

        fun begin() {
            val toEngine = FileOutputStream(socket.fileDescriptor)
            val fromEngine = FileInputStream(socket.fileDescriptor)
            run("usb-in") {
                val buffer = ByteArray(readBuffer)
                while (true) {
                    val n = read(buffer, 0, buffer.size)
                    if (n < 0) break
                    toEngine.write(buffer, 0, n)
                }
            }
            run("usb-out") {
                val buffer = ByteArray(ENGINE_READ)
                while (true) {
                    val n = fromEngine.read(buffer)
                    if (n < 0) break
                    writeAll(write, buffer, n)
                }
            }
        }

        private fun run(name: String, body: () -> Unit) = thread(name = name) {
            try {
                body()
            } catch (e: Exception) {
                AppLog.write("usb", "$name stopped: $e")
            } finally {
                close()
            }
        }

        fun close() {
            if (!closed.compareAndSet(false, true)) return
            runCatching { Os.shutdown(socket.fileDescriptor, OsConstants.SHUT_RDWR) }
            runCatching { socket.close() }
            runCatching(release)
            if (link === this) link = null
            emit(PlatformEvent(PlatformEventKind.USB_DISCONNECTED))
        }
    }

    private companion object {
        const val PERMISSION = "app.nearvolt.USB_PERMISSION"
        const val SCAN_EVERY_MS = 1_500L
        const val ASK_ACCESSORY = "ask:accessory"
        const val ACCESSORY = "accessory"

        /** Manufacturer, model, description, version, URI and serial. Android shows the URI when the other phone lacks the app. */
        val IDENTITY = listOf("Nearvolt", "Nearvolt", "Nearvolt file transfer", "1", "https://github.com/vishalpa8/Nearvolt/releases/latest", "1")

        const val GOOGLE = 0x18D1
        /** Accessory, and accessory with ADB. */
        val ACCESSORY_PRODUCTS = 0x2D00..0x2D01
        const val AOA_GET_PROTOCOL = 51
        const val AOA_SEND_STRING = 52
        const val AOA_START = 53
        const val VENDOR_IN = UsbConstants.USB_DIR_IN or UsbConstants.USB_TYPE_VENDOR
        const val VENDOR_OUT = UsbConstants.USB_DIR_OUT or UsbConstants.USB_TYPE_VENDOR
        const val TIMEOUT_MS = 1000

        /** The accessory driver hands out at most 16 KiB per read. */
        const val ACCESSORY_READ = 16 * 1024
        const val HOST_READ = 64 * 1024

        /** Odd-sized, so full reads never land on a packet boundary. */
        const val ENGINE_READ = 64 * 1024 - 1

        /** Divides every USB bulk packet size: 64, 512 and 1024 bytes. */
        const val SMALLEST_PACKET = 64

        /** Phones show only these interface classes, or none when charging only. Keyboards, drives, hubs and audio are left alone. */
        val PHONE_CLASSES = setOf(
            UsbConstants.USB_CLASS_STILL_IMAGE,
            UsbConstants.USB_CLASS_VENDOR_SPEC,
            UsbConstants.USB_CLASS_COMM,
            UsbConstants.USB_CLASS_CDC_DATA,
            UsbConstants.USB_CLASS_WIRELESS_CONTROLLER,
        )

        fun looksLikePhone(device: UsbDevice) = device.deviceClass != UsbConstants.USB_CLASS_HUB &&
            (0 until device.interfaceCount).all { device.getInterface(it).interfaceClass in PHONE_CLASSES }

        /** What the bulk packet size of an accessory link means. A phone-to-phone link is often stuck at USB 2. */
        fun speedName(packet: Int) = when {
            packet >= 1024 -> "USB 3, SuperSpeed (up to about 400 MB/s)"
            packet >= 512 -> "USB 2, high speed (at most about 35 MB/s)"
            else -> "USB 1, full speed (about 1 MB/s)"
        }

        /**
         * Writes so the last USB packet is short. A read on the other side then
         * returns right away instead of waiting for more data to fill its buffer.
         */
        fun writeAll(write: Transfer, buffer: ByteArray, length: Int) {
            val split = if (length % SMALLEST_PACKET == 0) length - 1 else length
            var done = 0
            while (done < split) done += write(buffer, done, split - done)
            if (split < length) write(buffer, split, 1)
        }
    }
}
