// Simple web demo for Motion Tracker Dance Coach API
// Adjust BACKEND_BASE_URL to point to your FastAPI server.

let BACKEND_BASE_URL = "http://localhost:8000";

function getBackendBaseUrl() {
  const input = document.getElementById("backendBaseUrl");
  if (input && input.value.trim() !== "") {
    BACKEND_BASE_URL = input.value.trim();
  }
  return BACKEND_BASE_URL;
}

function setStatus(message, isError = false) {
  const el = document.getElementById("status");
  if (!el) return;
  el.textContent = message;
  el.style.color = isError ? "red" : "inherit";
}

function clearFileInput(input) {
  if (!input) return;
  // Most browsers allow clearing programmatically
  input.value = "";
}

async function resetDemo() {
  try {
    const baseUrl = getBackendBaseUrl();

    // First, ask backend to clear all stored data (references + uploads)
    try {
      const resp = await fetch(baseUrl + "/dance/reset", {
        method: "POST",
      });
      if (!resp.ok) {
        const text = await resp.text();
        throw new Error("后端清空数据失败: " + text);
      }
    } catch (err) {
      console.error(err);
      // 直接显示错误并返回，不再继续本地重置，避免状态不一致
      setStatus(String(err), true);
      return;
    }

    // Clear UI state ("history") in the page
    const nameInput = document.getElementById("refName");
    const refFileInput = document.getElementById("refFile");
    const practiceFileInput = document.getElementById("practiceFile");
    const select = document.getElementById("refSelect");
    const listDiv = document.getElementById("refList");
    const resultDiv = document.getElementById("result");

    if (nameInput) nameInput.value = "";
    clearFileInput(refFileInput);
    clearFileInput(practiceFileInput);

    if (select) select.innerHTML = "";
    if (listDiv) listDiv.innerHTML = "";
    if (resultDiv) resultDiv.textContent = "";

    setStatus("已清空后端所有上传记录，正在重新加载参考列表...");
    await listReferences();
    setStatus("所有历史记录已清空，并已重新加载参考列表。");
  } catch (err) {
    console.error(err);
    setStatus(String(err), true);
  }
}

async function uploadReference() {
  try {
    const baseUrl = getBackendBaseUrl();
    const nameInput = document.getElementById("refName");
    const fileInput = document.getElementById("refFile");

    if (!nameInput.value.trim()) {
      setStatus("请先填写参考舞蹈名称。", true);
      return;
    }
    if (!fileInput.files || fileInput.files.length === 0) {
      setStatus("请先选择一个参考舞蹈视频文件。", true);
      return;
    }

    setStatus("正在上传参考视频并生成参考序列...");

    const formData = new FormData();
    formData.append("name", nameInput.value.trim());
    formData.append("video", fileInput.files[0]);

    const resp = await fetch(baseUrl + "/dance/reference/upload", {
      method: "POST",
      body: formData,
    });

    if (!resp.ok) {
      const text = await resp.text();
      throw new Error("上传参考失败: " + text);
    }
    const data = await resp.json();
    setStatus(`参考上传成功：${data.name}（${data.num_frames} 帧）`);
    await listReferences(); // refresh
  } catch (err) {
    console.error(err);
    setStatus(String(err), true);
  }
}

async function listReferences() {
  try {
    const baseUrl = getBackendBaseUrl();
    const resp = await fetch(baseUrl + "/dance/reference/list");
    if (!resp.ok) {
      const text = await resp.text();
      throw new Error("获取参考列表失败: " + text);
    }
    const data = await resp.json();
    const items = data.items || [];

    const select = document.getElementById("refSelect");
    const listDiv = document.getElementById("refList");
    if (!select || !listDiv) return;

    select.innerHTML = "";
    listDiv.innerHTML = "";

    if (items.length === 0) {
      listDiv.textContent = "当前没有参考，请先上传一个参考舞蹈视频。";
      return;
    }

    items.forEach((item) => {
      const option = document.createElement("option");
      option.value = item.name;
      const seconds = (item.num_frames / 30).toFixed(1);
      option.textContent = `${item.name}（约 ${seconds} 秒）`;
      select.appendChild(option);
    });

    const ul = document.createElement("ul");
    items.forEach((item) => {
      const li = document.createElement("li");
      const seconds = (item.num_frames / 30).toFixed(1);
      li.textContent = `${item.name} - 约 ${seconds} 秒`;
      ul.appendChild(li);
    });
    listDiv.appendChild(ul);
  } catch (err) {
    console.error(err);
    setStatus(String(err), true);
  }
}

async function analyzePractice() {
  try {
    const baseUrl = getBackendBaseUrl();
    const select = document.getElementById("refSelect");
    const fileInput = document.getElementById("practiceFile");
    const resultDiv = document.getElementById("result");

    if (!select.value) {
      setStatus("请先选择一个参考动作。", true);
      return;
    }
    if (!fileInput.files || fileInput.files.length === 0) {
      setStatus("请先选择一个练习视频文件。", true);
      return;
    }

    setStatus("正在上传练习视频并分析...");
    resultDiv.textContent = "";

    const formData = new FormData();
    formData.append("reference_name", select.value);
    formData.append("video", fileInput.files[0]);

    const resp = await fetch(baseUrl + "/dance/analyze-video", {
      method: "POST",
      body: formData,
    });

    if (!resp.ok) {
      const text = await resp.text();
      throw new Error("分析失败: " + text);
    }
    const data = await resp.json();
    setStatus("分析完成。");

    // Render results
    const overall = document.createElement("h3");
    overall.textContent = `总分：${data.overall_score.toFixed(1)} / 100`;
    resultDiv.appendChild(overall);

    const jointTitle = document.createElement("h4");
    jointTitle.textContent = "各关节得分：";
    resultDiv.appendChild(jointTitle);

    const jointList = document.createElement("ul");
    (data.joint_scores || []).forEach((js) => {
      const li = document.createElement("li");
      li.textContent = `${js.joint}: ${js.score.toFixed(
        1
      )} 分（距离 ${js.distance.toFixed(1)}）`;
      jointList.appendChild(li);
    });
    resultDiv.appendChild(jointList);

    const sugTitle = document.createElement("h4");
    sugTitle.textContent = "优化建议：";
    resultDiv.appendChild(sugTitle);

    const suggestions = data.suggestions || [];
    if (suggestions.length === 0) {
      const p = document.createElement("p");
      p.textContent = "动作已经非常接近参考，无需特别调整。";
      resultDiv.appendChild(p);
    } else {
      suggestions.forEach((sug) => {
        const card = document.createElement("div");
        card.className = "suggestion-card";
        const title = document.createElement("div");
        title.className = "suggestion-title";
        title.textContent = sug.title;
        const detail = document.createElement("div");
        detail.className = "suggestion-detail";
        detail.textContent = sug.detail;
        card.appendChild(title);
        card.appendChild(detail);
        resultDiv.appendChild(card);
      });
    }
  } catch (err) {
    console.error(err);
    setStatus(String(err), true);
  }
}

window.addEventListener("DOMContentLoaded", () => {
  // Try initial reference list load
  listReferences();
});

