# HTTP and HTTPS

HTTP and HTTPS connections open the page in a tab, in WebKit, the engine Safari uses. It suits the web interfaces of routers, switches, iLO and the like.

## Signing in

The user name and password stored for the connection are filled into the page's sign-in form, also when the form sits in a frame of the page, as it does on iLO. They go to the connection's own server only: a frame from another one is left empty. With HTTP rather than HTTPS they cross the network unencrypted, like everything else on the page.

## Certificates

A device with a self-signed certificate is common, and so is an intercepted connection; the two look the same. When the system does not trust a certificate, the app shows its SHA-256 fingerprint and asks. **Trust** remembers that exact certificate for that host, and you are asked again if it ever changes.

## Old devices

An old device may choose encryption that browsers now call deprecated; an iLO 4 can take triple DES. Its page opens all the same, for the connection's own server only, and the certificate is asked about as above. The oldest version a web tab speaks is TLS 1.2, so the page of a device that stops at TLS 1.1 stays empty.
