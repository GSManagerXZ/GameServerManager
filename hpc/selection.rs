// Included inside dev-run's release module in the private job snapshot only.
pub fn hpc_selection(args: &[std::ffi::OsString]) -> Result<()> {
    let root = std::env::current_dir()?;
    let output = Path::new(&args[2]);
    if args[1] == "agent" || args[1] == "metadata" {
        let with_panel = args[1] == "metadata";
        let workspace = crate::session::Workspace::open(&root)?;
        let selection = Selection { agent: true, client: with_panel, plugins: vec![] };
        let panel = with_panel.then(|| panel_root(&root)).transpose()?;
        build_publication(&root, &workspace.home, output, &selection, panel.as_deref(), false)?;
        return Ok(());
    }
    let os = if args[1] == "windows" { "windows" } else {
        ensure!(args[1] == "linux", "Invalid plugin target");
        "linux"
    };
    let bin = Path::new(&args[3]);
    let catalog: BuildManifest = read_json(&root.join("plugins/build-manifest.json"))?;
    fs::create_dir_all(output.join("docs"))?;
    fs::write(output.join("README.md"), PACKAGE_README)?;
    let mut files = vec![payload(output, "README.md")?];
    let mut components = vec![];
    for arg in &args[4..] {
        let id = arg.to_str().context("Invalid ID")?;
        let p = catalog.plugins.iter().find(|p| p.id == id).context("Unknown plugin")?;
        ensure!(segment(id) && segment(&p.binary) && p.target_issue(os, ARCH).is_none(), "Invalid target: {id}");
        let mut pm = p.manifest(os, ARCH);
        pm.entry = if os == "windows" { format!("{}.exe", p.binary) } else { p.binary.clone() };
        pm.validate_metadata()?;
        let binary = bin.join(&pm.entry);
        if let Some(module) = &p.go_module {
            ensure!(segment(module), "Invalid Go module");
            let notice = format!("docs/{id}-go-notices.txt");
            go::Build::check(&root.join("plugins").join(module), os, ARCH)?
                .compile(&binary, &output.join(&notice))?;
            files.push(payload(output, &notice)?);
        }
        let path = format!("plugins/{id}");
        let file = copy(output, &binary, &format!("{path}/{}", pm.entry))?;
        let meta = format!("{path}/plugin.json");
        write_json(&output.join(&meta), &pm)?;
        components.push(Component {
            id: p.id.clone(), kind: "plugin".into(), version: p.version.clone(), path,
            package_digest: Some(gsm_release_package::plugin_digest(&pm, &file.sha256)?),
            panel_schema: None, default_selected: (!p.default_selected()).then_some(false),
            dependencies: vec![Dependency { id: "gsm-agent".into(), ipc_major: Some(pm.ipc_major) }],
            plugin_manifest: Some(pm), files: vec![file, payload(output, &meta)?],
        });
        if os == "linux" && id == "file.manager" {
            let meta = cargo_metadata(&root)?;
            let exe = meta.release_dir("x86_64-unknown-linux-musl").join("gsm-file-executor");
            let path = "bin/gsm-file-executor";
            components.push(Component {
                id: "gsm-file-executor".into(), kind: "fileExecutor".into(),
                version: meta.version("gsm-file-access")?, path: path.into(), package_digest: None,
                panel_schema: None, plugin_manifest: None, default_selected: None,
                dependencies: vec![], files: vec![copy(output, &exe, path)?],
            });
        }
    }
    ensure!(!components.is_empty(), "No selected plugins");
    write_json(&output.join(RELEASE_MANIFEST_PATH), &ReleaseManifest {
        format_version: 2, os, arch: ARCH, components: &components, files,
    })
}
