// Run with Node from the Flutter root. Synthetic inputs for the Android file
// picker, with no real customer, order or payment information.
"use strict";
const fs = require("node:fs");
const path = require("node:path");

const output = path.join("build", "receipt-fixtures");
fs.mkdirSync(output, {recursive: true});

function receipt(pages) {
  const contents = [
    "BT", "/F 24 Tf", "30 530 Td", "(Shop) Tj",
    "0 -52 Td", "(Invoice #A012) Tj",
    "0 -52 Td", "(2 L Milk 30.00) Tj",
    "0 -52 Td", "(Total 30.00) Tj", "ET", "",
  ].join("\n");
  const ids = Array.from({length: pages}, (_, index) => (index + 5) + " 0 R");
  const objects = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Count " + pages + " /Kids [" + ids.join(" ") + "] >>",
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    "<< /Length " + contents.length + " >>\nstream\n" + contents + "endstream",
    ...ids.map(() => "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 600] " +
      "/Resources << /Font << /F 3 0 R >> >> /Contents 4 0 R >>"),
  ];
  // All offsets are bytes. Keep the sample text and PDF operators ASCII.
  let pdf = "%PDF-1.4\n";
  const offsets = [];
  objects.forEach((value, index) => {
    offsets.push(pdf.length);
    pdf += (index + 1) + " 0 obj\n" + value + "\nendobj\n";
  });
  const start = pdf.length;
  const size = objects.length + 1;
  pdf += "xref\n0 " + size + "\n0000000000 65535 f \n";
  for (const offset of offsets) pdf += String(offset).padStart(10, "0") + " 00000 n \n";
  return pdf + "trailer\n<< /Size " + size + " /Root 1 0 R >>\nstartxref\n" + start + "\n%%EOF\n";
}

const good = receipt(1);
fs.writeFileSync(path.join(output, "HomiReceipt.pdf"), good);
fs.writeFileSync(path.join(output, "HomiBad.pdf"), "%PDF-bad");
fs.writeFileSync(path.join(output, "HomiLong.pdf"), receipt(6));
fs.writeFileSync(path.join(output, "HomiLarge.pdf"), good.padEnd(12 * 1024 * 1024 + 1));
