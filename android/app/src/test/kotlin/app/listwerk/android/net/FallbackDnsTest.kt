package app.listwerk.android.net

import okhttp3.Dns
import java.net.InetAddress
import java.net.UnknownHostException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith

class FallbackDnsTest {
    private val address = InetAddress.getByAddress(byteArrayOf(1, 2, 3, 4))
    private val host = "xn--mller-kva.example"
    private fun resolver(block: (String) -> List<InetAddress>): Dns = object : Dns {
        override fun lookup(hostname: String): List<InetAddress> = block(hostname)
    }

    @Test
    fun prefersSystemDnsEvenWhenFallbackIsEnabled() {
        val dns = NextcloudFallbackDns(resolver { listOf(address) }, { true }) {
            error("Fallback must not run when system DNS succeeds")
        }
        assertEquals(listOf(address), dns.lookup(host))
    }

    @Test
    fun fallbackOnlyForExplicitlyAllowedHost() {
        var calls = 0
        val dns = NextcloudFallbackDns(resolver { throw UnknownHostException(it) }, { it == host }) {
            resolver { calls++; listOf(address) }
        }
        assertEquals(listOf(address), dns.lookup(host))
        assertFailsWith<UnknownHostException> { dns.lookup("other.example") }
        assertEquals(1, calls)
    }

    @Test
    fun failureRemainsAResolutionError() {
        val dns = NextcloudFallbackDns(resolver { throw UnknownHostException(it) }, { true }) {
            resolver { throw UnknownHostException(it) }
        }
        assertFailsWith<UnknownHostException> { dns.lookup(host) }
    }
}
