-- Forwards the verified client leaf certificate as one URL-encoded PEM header.
-- Only the leaf: OpenBao answers 400 ("too many values for client certificate
-- header") when the header appears more than once, e.g. with the chain cert.
function client_cert(txn, t)
  local der = txn.f:ssl_c_der()

  if type(der) == 'nil' then
    return
  end

  local pem = "-----BEGIN CERTIFICATE-----"
  pem = pem .. "\n"
  pem = pem .. txn.c:base64(der)
  pem = pem .. "\n"
  pem = pem .. "-----END CERTIFICATE-----"

  pem = txn.c:url_enc(pem, "query")

  if t == "req" then
    txn.http:req_add_header("X-SSL-Client-Cert", pem)
  end
  if t == "res" then
    txn.http:res_add_header("X-SSL-Client-Cert", pem)
  end

end

core.register_action("clientcert", { "http-req", "http-res" }, client_cert, 1)
