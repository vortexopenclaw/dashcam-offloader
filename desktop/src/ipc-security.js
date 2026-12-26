// pathToFileURL encodes ~ [ ] ^ but the loaded page's URL keeps them, so two spellings
// of the same file are compared decoded. Anything else about the URL must be identical.
function bundledFilePath(value) {
  if (typeof value !== "string" || /[?#]|%2f|%5c/i.test(value)) return null;
  try {
    const url = new URL(value);
    return url.protocol === "file:" && url.host === "" ? decodeURIComponent(url.pathname) : null;
  } catch {
    return null;
  }
}

function isExpectedURL(actualURL, expectedURL) {
  if (actualURL === expectedURL) return true;
  const actualPath = bundledFilePath(actualURL);
  return actualPath !== null && actualPath === bundledFilePath(expectedURL);
}

function assertTrustedSender(event, expectedURL) {
  if (!event?.senderFrame || !isExpectedURL(event.senderFrame.url, expectedURL)) {
    throw new Error("This request did not come from the Dashcam Offloader window.");
  }
}

module.exports = { assertTrustedSender };
