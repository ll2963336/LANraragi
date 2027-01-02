/**
 * Batch Operations
 */
import * as LRR from "./mod/common.js";
import * as Server from "./mod/server.js";
import I18N from "i18n";

const Batch = {};

Batch.socket = {};
Batch.treatedArchives = 0;
Batch.totalArchives = 0;
Batch.currentOperation = "";
Batch.currentPlugin = "";

Batch.initializeAll = function () {
    // bind events to DOM
    $(document).on("change.batch-operation", "#batch-operation", Batch.selectOperation);
    $(document).on("change.plugin", "#plugin", Batch.showOverride);
    $(document).on("click.override", "#override", Batch.showOverride);
    $(document).on("click.check-uncheck", "#check-uncheck", Batch.checkAll);
    $(document).on("click.start-batch", "#start-batch", Batch.startBatchCheck);
    $(document).on("click.restart-job", "#restart-job", Batch.restartBatchUI);
    $(document).on("click.cancel-job", "#cancel-job", Batch.cancelBatch);
    $(document).on("click.server-config", "#server-config", () => LRR.openInNewTab(new LRR.ApiURL("/config")));
    $(document).on("click.plugin-config", "#plugin-config", () => LRR.openInNewTab(new LRR.ApiURL("/config/plugins")));
    $(document).on("click.return", "#return", () => { window.location.href = new LRR.ApiURL("/"); });
    $(document).on("click.batch-reset-selection", "#batch-reset-selection", () => {
        localStorage.removeItem("msmSelection");
        Batch.loadAllArchives();
    });
    $(document).on("change.batch-selection", "#archivelist input", updateStartButton);
    updateStartButton();

    Batch.selectOperation();
    Batch.showOverride();


    // If a selected subset of archives is present, load only those archives.
    // Otherwise load the full archive list.
    const msmSelection = localStorage.getItem("msmSelection");
    if (msmSelection) {
        try {
            const ids = JSON.parse(msmSelection);
            if (Array.isArray(ids) && ids.length > 0) {
                Batch.loadSelectionOnly(ids, msmSelection);
                return;
            }
        } catch (e) {
            console.warn("Failed to parse msmSelection:", e);
        }
    }

    Batch.loadAllArchives();
};

/**
 * Show the matching rows depending on the selected operation.
 */
Batch.selectOperation = function () {
    Batch.currentOperation = $("#batch-operation").val();

    $(".operation").hide();
    $(`.${Batch.currentOperation}-operation`).show();
};

/**
 * Show the matching override arguments for the selected plugin.
 */
Batch.showOverride = function () {
    Batch.currentPlugin = $("#plugin").val();

    const cooldown = $(`#${Batch.currentPlugin}-timeout`).html();
    $("#cooldown").html(cooldown);
    $("#timeout").val(cooldown);

    $(".arg-override").hide();

    if ($("#override")[0].checked) { $(`.${Batch.currentPlugin}-arg`).show(); }
};

function updateStartButton() {
    $("#start-batch").prop("disabled", !document.querySelector("#archivelist input:checked"));
}

function showArchives(archives, checked) {
    // 全库可能有数万条记录，集中插入，避免逐行修改页面。
    const rows = archives.map(({ arcid, title, isnew }) => {
        const label = LRR.encodeHTML(title) + (isnew === "true" ? " 🆕" : "");
        return `<li><input type='checkbox' name='archive' id='${arcid}' class='archive' ${checked ? "checked" : ""}><label for='${arcid}'>${label}</label></li>`;
    });
    $("#archivelist").html(rows.join(""));
    $("#no-archives-msg").toggle(!rows.length);
    $("#arclist-container").show();
    $("#loading-placeholder").hide();
    updateStartButton();
}

// 只有这两个接口明确返回对象不存在时才跳过。断网、未登录等错误不能清除选择。
async function loadSelectedItem(id, tank, missing) {
    const path = tank ? `/api/tankoubons/${id}` : `/api/archives/${id}/metadata`;
    const response = await fetch(new LRR.ApiURL(path));
    const data = await response.json();
    if (response.status === 400 && data.success === 0 && data.operation === (tank ? "get_tankoubon" : "metadata")) {
        missing.add(id);
        return null;
    }
    if (!response.ok || (tank ? !Array.isArray(data.archives) : data.arcid !== id)) {
        throw new Error(data.error || response.statusText);
    }
    return data;
}

function showLoadError(error) {
    console.error(error);
    $("#loading-placeholder").hide();
    $("#no-archives-msg").text(I18N.ArchiveListLoadFailure).show();
    $("#arclist-container").show();
}

Batch.loadSelectionOnly = async function (ids, savedSelection) {
    const missing = new Set();
    const selection = [...new Set(ids)];
    const tanks = [];
    const archiveIds = new Set();
    for (const id of selection) {
        if (typeof id === "string" && /^TANK_\d{10}$/.test(id)) tanks.push(id);
        else archiveIds.add(id);
    }

    try {
        const groups = await Promise.all(tanks.map((id) => loadSelectedItem(id, true, missing)));
        // 合订本和单独勾选可能指向同一本书，在发请求前去重。
        for (const group of groups) {
            group?.archives.forEach((id) => archiveIds.add(id));
        }
        const results = await Promise.all([...archiveIds].map((id) => {
            if (typeof id === "string" && /^[a-f0-9]{40}$/.test(id)) return loadSelectedItem(id, false, missing);
            missing.add(id);
            return null;
        }));
        const archives = results.filter(Boolean);
        // 单独更新 batch.js 时，旧版服务器可能尚未提供这条译文。
        const skipped = I18N.BatchSelectionSkipped ?? ((n) => navigator.language.startsWith("zh")
            ? `上次選擇中有 ${n} 項已無法存取，已略過。` : `Skipped ${n} unavailable items from your previous selection.`);
        const notice = missing.size ? skipped(missing.size) : "";

        if (archives.length) {
            showArchives(archives, true);
            $("#msm-banner-count").text([I18N.BatchSelectionBanner(archives.length), notice].join(" ").trim());
            $("#msm-banner").show();
        } else {
            // 旧选择全部失效或合订本为空时，恢复列表，但不把任务转移到其他档案。
            const loaded = await Batch.loadAllArchives({ notice: notice || I18N.BatchSelectionBanner(0), precheck: false });
            if (!loaded) return;
        }

        // 等待请求期间其他标签页可能已经更新选择，只清理本次读取的旧 ID。
        if ((missing.size || !archives.length) && localStorage.getItem("msmSelection") === savedSelection) {
            const remaining = archives.length ? selection.filter((id) => !missing.has(id)) : [];
            if (remaining.length) localStorage.setItem("msmSelection", JSON.stringify(remaining));
            else localStorage.removeItem("msmSelection");
        }
    } catch (error) {
        showLoadError(error);
    }
};

Batch.loadAllArchives = async function ({ notice = "", precheck = true } = {}) {
    $("#archivelist").empty();
    updateStartButton();
    $("#msm-banner").text(notice).toggle(Boolean(notice));
    $("#arclist-container").hide();
    $("#loading-placeholder").show();

    try {
        const archives = await Server.callAPISilent("/api/archives", "GET");
        showArchives(archives, false);
        $("#check-uncheck").show();
        if (precheck) {
            Server.callAPI("/api/archives/untagged", "GET", null, I18N.UntaggedLoadFailure, (ids) => {
                preCheckInternal(ids);
                updateStartButton();
            });
        }
        return true;
    } catch (error) {
        showLoadError(error);
        return false;
    }
};

function preCheckInternal(ids) {
    ids.forEach((id) => {
        const checkbox = document.getElementById(id);

        if (checkbox != null) {
            checkbox.checked = true;
            // Prepend matching <li> element to the top of the list
            checkbox.parentElement.parentElement.prepend(checkbox.parentElement);
        }
    });
}

/**
 * Pop up a confirm dialog if operation is destructive.
 */
Batch.startBatchCheck = function () {
    if (!document.querySelector("#archivelist input:checked")) return;
    if (Batch.currentOperation === "delete") {
        LRR.showPopUp({
            text: I18N.ConfirmArchivesDeletion,
            icon: "warning",
            showCancelButton: true,
            focusConfirm: false,
            confirmButtonText: I18N.ConfirmYes,
            reverseButtons: true,
            confirmButtonColor: "#d33",
        }).then((result) => {
            if (result.isConfirmed) {
                Batch.startBatch();
            }
        });
    } else {
        Batch.startBatch();
    }
};

/**
 * Get the titles who have been checked in the batch tagging list, and update their tags.
 * This crafts a JSON list to send to the batch tagging websocket service.
 */
Batch.startBatch = function () {
    $(".tag-options").hide();

    $("#log-container").html(I18N.BatchOperationStart + "\n************\n");
    $("#cancel-job").show();
    $("#restart-job").hide();
    $(".job-status").show();

    const checkeds = document.querySelectorAll("input[name=archive]:checked");

    // Extract IDs from nodelist
    const arcs = Array.from(checkeds).map((item) => item.id);
    let args = [];

    // Reset counts
    Batch.treatedArchives = 0;
    Batch.totalArchives = arcs.length;
    $("#arcs").html(0);
    $("#totalarcs").html(arcs.length);
    $(".bar").attr("style", "width: 0%;");

    // Only add values into the override argument array if the checkbox is on
    const arginputs = $(`.${Batch.currentPlugin}-argvalue`);
    if ($("#override")[0].checked) {
        args = Array.from(arginputs).map((item) => {
            // Checkbox inputs are handled by looking at the checked prop instead of the value.
            if (item.type !== "checkbox") {
                return item.value;
            } else {
                return item.checked ? 1 : 0;
            }
        });
    }

    // Initialize websocket connection
    const timeout = (Batch.currentOperation === "plugin") ? $("#timeout").val() : 0;
    const commandBase = {
        operation: Batch.currentOperation,
        plugin: Batch.currentPlugin,
        category: $("#category").val(),
        args,
    };

    // Close any existing connection
    // eslint-disable-next-line no-empty
    try { Batch.socket.close(); } catch { }

    let wsProto = "ws://";
    if (document.location.protocol === "https:") wsProto = "wss://";
    let socket_path = new LRR.ApiURL("/batch/socket");
    Batch.socket = new WebSocket(`${wsProto + window.location.host}${socket_path}`);

    Batch.socket.onopen = function () {
        const command = commandBase;
        command.archive = arcs.splice(0, 1)[0];

        console.log(command);
        Batch.socket.send(JSON.stringify(command));
    };

    Batch.socket.onmessage = function (event) {
        // Update log
        Batch.updateBatchStatus(event);

        // If there are no archives left, end session
        if (arcs.length === 0) {
            Batch.socket.close(1000);
            return;
        }

        if (timeout !== 0) {
            $("#log-container").append(I18N.BatchSleeping(timeout));
            $("#log-container").append("\n");
        }
        // Wait timeout and pass next archive
        setTimeout(() => {
            const command = commandBase;
            command.archive = arcs.splice(0, 1)[0];

            console.log(command);
            Batch.socket.send(JSON.stringify(command));
        }, timeout * 1000);
    };

    Batch.socket.onerror = Batch.batchError;
    Batch.socket.onclose = Batch.endBatch;
};

/**
 * On websocket message, update the UI to show the archive currently being treated
 * @param {*} event The websocket message
 */
Batch.updateBatchStatus = function (event) {
    const msg = JSON.parse(event.data);

    if (msg.success === 0) {
        $("#log-container").append(I18N.BatchOperationError(msg.id, msg.message));
    } else {
        switch (Batch.currentOperation) {
            case "plugin":
                $("#log-container").append(I18N.BatchSuccessPlugin(msg.id, Batch.currentPlugin, msg.tags));
                break;
            case "delete":
                $("#log-container").append(I18N.BatchSuccessDelete(msg.id, msg.filename));
                break;
            case "tagrules":
                $("#log-container").append(I18N.BatchSuccessTagRul(msg.id, msg.tags));
                break;
            case "addcat":
                // Append the message at the end of this log,
                // as it can contain the warning about the ID already being in the category
                $("#log-container").append(I18N.BatchSuccessCategr(msg.id, msg.category, msg.message));
                break;
            case "clearnew": {
                $("#log-container").append(I18N.BatchSuccessClrNew(msg.id));
                // Remove last character from matching row
                const t = $(`#${msg.id}`).next().text().replace("🆕", "");
                $(`#${msg.id}`).next().text(t);
                break;
            }
            default:
                $("#log-container").append(I18N.BatchUnknownOperat(Batch.currentOperation, msg.message));
                break;
        }

        $("#log-container").append("\n\n");

        // Uncheck ID in list
        $(`#${msg.id}`)[0].checked = false;

        if (msg.title !== undefined && msg.title !== "") {
            $("#log-container").append(I18N.BatchChangedTitle(msg.title));
            $("#log-container").append("\n");
        }
    }

    // Update counts
    Batch.treatedArchives += 1;

    const percentage = Batch.treatedArchives / Batch.totalArchives;
    $(".bar").attr("style", `width: ${percentage * 100}%;`);
    $("#arcs").html(Batch.treatedArchives);

    Batch.scrollLogs();
};

/**
 * Handle websocket errors.
 */
Batch.batchError = function () {
    $("#log-container").append("************\n" + I18N.BatchOperationFailed + "\n");
    Batch.scrollLogs();

    LRR.toast({
        heading: I18N.BatchFailHeader,
        text: I18N.BatchFailBody,
        icon: "error",
        hideAfter: false,
    });
};

/**
 * Handle WS connection close events.
 * @param {*} event The closing event
 */
Batch.endBatch = function (event) {
    let status = "info";

    if (event.code === 1001) { status = "warning"; }

    $("#log-container").append(`************\n${event.reason}(code ${event.code})\n`);
    Batch.scrollLogs();

    LRR.toast({
        heading: I18N.BatchOperationEnd,
        icon: status,
    });

    // Delete the search cache after a finished session
    Server.callAPI("/api/search/cache", "DELETE", null, I18N.ErrorDeletingCache, null);

    $("#cancel-job").hide();

    if (Batch.currentOperation === "delete") {
        $("#log-container").append(I18N.BatchReloadingPage + "\n");
        setTimeout(() => { window.location.reload(); }, 5000);
    } else {
        $("#restart-job").show();
    }
};

Batch.checkAll = function () {
    const hasUnchecked = document.querySelector("#archivelist input:not(:checked)");
    $("#archivelist input").prop("checked", Boolean(hasUnchecked));
    updateStartButton();
};

Batch.scrollLogs = function () {
    $("#log-container").scrollTop($("#log-container").prop("scrollHeight"));
};

Batch.cancelBatch = function () {
    $("#log-container").append(I18N.BatchCancelling + "\n");
    Batch.socket.close();
};

Batch.restartBatchUI = function () {
    updateStartButton();
    $(".tag-options").show();
    $(".job-status").hide();
};

jQuery(() => {
    Batch.initializeAll();
});
