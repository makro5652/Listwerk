package app.listwerk.android.net

import app.listwerk.core.DavError
import app.listwerk.core.HttpRequest
import app.listwerk.core.HttpResponse
import app.listwerk.core.HttpTransport
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Dns
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.dnsoverhttps.DnsOverHttps
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.IOException
import java.net.ConnectException
import java.net.InetAddress
import java.net.NoRouteToHostException
import java.net.UnknownHostException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** OkHttp-Implementierung des Transports aus :core. Kein Cookie-Speicher, kein Cache; TLS-Prüfung bleibt auf Systemstandard. */
class OkHttpTransport(private val client: OkHttpClient = defaultClient()) : HttpTransport {

    override suspend fun send(request: HttpRequest): HttpResponse {
        val call = client.newCall(toOkHttp(request))
        return suspendCancellableCoroutine { cont ->
            cont.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    // Nur vor dem Versand erkennbare Verbindungsfehler dürfen Login-POSTs wiederholen.
                    val retryable = e is UnknownHostException || e is ConnectException || e is NoRouteToHostException
                    if (cont.isActive) cont.resumeWithException(DavError.Network(e.message ?: e.javaClass.simpleName, retryable))
                }

                override fun onResponse(call: Call, response: Response) {
                    response.use { r ->
                        try {
                            val body = r.body?.bytes() ?: ByteArray(0)
                            val headers = HashMap<String, String>()
                            for (name in r.headers.names()) headers[name.lowercase()] = r.headers[name] ?: ""
                            if (cont.isActive) cont.resume(HttpResponse(r.code, headers, body))
                        } catch (e: IOException) {
                            if (cont.isActive) cont.resumeWithException(DavError.Network(e.message ?: e.javaClass.simpleName))
                        }
                    }
                }
            })
        }
    }

    private fun toOkHttp(req: HttpRequest): Request {
        val builder = Request.Builder().url(req.url)
        var contentType: String? = null
        for ((k, v) in req.headers) {
            if (k.equals("Content-Type", ignoreCase = true)) contentType = v else builder.header(k, v)
        }
        val mustHaveBody = req.method in setOf("POST", "PUT", "PATCH", "PROPPATCH", "REPORT")
        val body: RequestBody? = when {
            req.method == "GET" || req.method == "HEAD" -> null
            req.body != null -> req.body!!.toRequestBody(contentType?.toMediaTypeOrNull())
            mustHaveBody -> ByteArray(0).toRequestBody(contentType?.toMediaTypeOrNull())
            else -> null
        }
        return builder.method(req.method, body).build()
    }

    companion object {
        fun defaultClient(allowFallback: (String) -> Boolean = { false }): OkHttpClient {
            // Getrennter TLS-gesicherter DNS-Client: keine API-Zugangsdaten oder Aufgaben an den DNS-Anbieter.
            val secureDns by lazy {
                val bootstrap = OkHttpClient.Builder()
                    .callTimeout(12, TimeUnit.SECONDS)
                    .connectTimeout(5, TimeUnit.SECONDS)
                    .readTimeout(8, TimeUnit.SECONDS)
                    .followRedirects(false)
                    .followSslRedirects(false)
                    .build()
                DnsOverHttps.Builder()
                    .client(bootstrap)
                    .url("https://dns.google/dns-query".toHttpUrl())
                    .bootstrapDnsHosts(
                        InetAddress.getByAddress(byteArrayOf(8, 8, 8, 8)),
                        InetAddress.getByAddress(byteArrayOf(8, 8, 4, 4)),
                    )
                    .post(true)
                    .resolvePrivateAddresses(false)
                    .build()
            }
            return OkHttpClient.Builder()
                .dns(NextcloudFallbackDns(Dns.SYSTEM, allowFallback) { secureDns })
                .connectTimeout(20, TimeUnit.SECONDS)
                .readTimeout(40, TimeUnit.SECONDS)
                .writeTimeout(40, TimeUnit.SECONDS)
                .followRedirects(true)
                .followSslRedirects(false)
                .build()
        }
    }
}

/** Nutzt Google-DNS-over-HTTPS nur nach DNS-Ausfall für den ausdrücklich freigegebenen Host. */
internal class NextcloudFallbackDns(
    private val system: Dns,
    private val allowed: (String) -> Boolean,
    private val alternative: () -> Dns,
) : Dns {
    override fun lookup(hostname: String): List<InetAddress> {
        try {
            val addresses = system.lookup(hostname)
            if (addresses.isNotEmpty()) return addresses
            throw UnknownHostException(hostname)
        } catch (systemError: UnknownHostException) {
            if (!allowed(hostname)) throw systemError
            try {
                val addresses = alternative().lookup(hostname)
                if (addresses.isNotEmpty()) return addresses
                throw UnknownHostException(hostname)
            } catch (alternativeError: UnknownHostException) {
                throw UnknownHostException("DNS failed for " + hostname + " (system and optional encrypted DNS)").apply {
                    initCause(alternativeError)
                    addSuppressed(systemError)
                }
            }
        }
    }
}
