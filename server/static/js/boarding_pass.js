// Boarding pass page (templates/boarding_pass.html). A file, not inline script: the page's
// Content-Security-Policy runs only scripts from /static (app/core/security.py).
(function () {
  // QR code of the ticket's signature, the same JSON as before it moved here
  var data = document.getElementById("signature-data");
  var target = document.getElementById("signature-qrcode");
  if (data && target) {
    new QRCode(target, {
      text: JSON.stringify(JSON.parse(data.textContent)),
      width: 128,
      height: 128,
      colorDark: "#000000",
      colorLight: "#ffffff",
      correctLevel: QRCode.CorrectLevel.H
    });
  }

  // "Add to Apple Wallet" only while the terms are accepted
  var agree = document.getElementById("agree-checkbox");
  var link = document.getElementById("submit-link");
  var img = document.getElementById("submit-img");
  if (agree && link && img) {
    var href = link.getAttribute("href");
    agree.addEventListener("change", function () {
      if (agree.checked) {
        link.style.opacity = 1;
        img.style.opacity = 1;
        link.setAttribute("href", href);
      } else {
        link.style.opacity = 0.5;
        img.style.opacity = 0.5;
        link.removeAttribute("href");
      }
    });
  }
})();
