import { helperPrefix } from "./helper.js";

var initialized = false;
var prefix = "";

function makeMovie(id, name, remarks) {
  return {
    vod_id: id,
    vod_name: name,
    vod_pic: "https://img.example/" + id + ".jpg",
    vod_remarks: prefix + remarks,
    vod_year: "2026",
    vod_area: "Probe",
    vod_play_from: "Line A",
    vod_play_url: "Episode 1$episode-token"
  };
}

export default {
  init: function (ext) {
    initialized = true;
    if (ext && typeof ext === "object" && typeof ext.prefix === "string") {
      prefix = ext.prefix + "-";
    }
    prefix = helperPrefix + "-" + prefix;
  },
  home: function () {
    return JSON.stringify({
      class: [{ type_id: "movie", type_name: "Movies", type_pid: "0" }],
      filters: {
        movie: [{
          key: "year",
          name: "Year",
          value: [{ v: "2026", n: "2026" }]
        }]
      },
      list: [makeMovie("home-1", "Home Probe", "home")]
    });
  },
  category: function (typeID, page) {
    return JSON.stringify({
      list: [makeMovie("cat-" + page, "Category Probe " + page, typeID)],
      page: page,
      pagecount: 2,
      total: 2
    });
  },
  detail: function (id) {
    return JSON.stringify({ list: [makeMovie(id, "Detail Probe", "detail")] });
  },
  search: function (keyword, quick, page) {
    return JSON.stringify({
      list: [makeMovie("search-" + page, keyword, "search")],
      page: page,
      pagecount: 1
    });
  },
  play: function (flag, id) {
    return {
      parse: 0,
      url: "https://media.example/" + id + ".mp4",
      header: {
        "Referer": "https://player.example/",
        "X-Probe": initialized ? flag : "not-initialized"
      }
    };
  }
};
