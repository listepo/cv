package ci
workflow: {
  name: "cloudflare static cv (manual)"
  "on": workflow_dispatch: inputs: {
    mode: {description:"Preview upload or reviewed production artifact deployment",type:"choice",options:["preview","production"],default:"preview",required:true}
    preview_run_id: {description:"Successful preview run ID (required for production)",type:"string",required:false}
    preview_manifest_sha256: {description:"Reviewed preview manifest SHA-256 (required for production)",type:"string",required:false}
  }
  permissions: contents:"read"
  concurrency: {group:"cloudflare-listepo-static", "cancel-in-progress":false}
  jobs: {
    build: {
      if: "github.ref == 'refs/heads/main' && github.event_name == 'workflow_dispatch'"
      "runs-on":"ubuntu-latest"
      "timeout-minutes":20
      permissions: {contents:"read",actions:"read"}
      steps:[
        {uses:"actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1",with:{ref:"${{ github.sha }}","persist-credentials":false}},
        {uses:"jdx/mise-action@409a78585f16b1cb5a75497118d8054c35839b01",with:{version:"2026.12.15",install:false}},
        {name:"Validate configuration and toolchain",env:{WORKER_NAME:"${{ vars.CLOUDFLARE_WORKER_NAME }}",MODE:"${{ inputs.mode }}"},run:#"""
          set -euo pipefail
          [[ "$WORKER_NAME" == listepo-site ]]
          [[ "$MODE" == preview || "$MODE" == production ]]
          mise install cue python
          mise exec -- bash ci/cue/gen.sh check
          mise exec -- python -m pip install --target "$RUNNER_TEMP/cv-hash" --no-deps --only-binary=:all: blake3==1.0.8
          """#},
        {name:"Build and verify exact CV source including PDF",if:"inputs.mode == 'preview'",env:{SITE_URL:"https://listepo.dev",SITE_BASE:"/",CI:"true"},run:#"""
          set -euo pipefail
          mise install node
          mise exec -- npm ci
          mise exec -- npm test
          CHROME_PATH="$(command -v google-chrome)"
          export CHROME_PATH
          test -x "$CHROME_PATH"
          "$CHROME_PATH" --version
          mise exec -- npm run build
          PYTHONPATH="$RUNNER_TEMP/cv-hash" mise exec -- python scripts/cloudflare-static.py prepare dist cv-manifest.json "$GITHUB_SHA" "$GITHUB_RUN_ID"
          """#},
        {name:"Validate earlier successful preview",if:"inputs.mode == 'production'",env:{GH_TOKEN:"${{ github.token }}",PREVIEW_RUN_ID:"${{ inputs.preview_run_id }}",MANIFEST_SHA:"${{ inputs.preview_manifest_sha256 }}"},run:#"""
          set -euo pipefail
          [[ "$PREVIEW_RUN_ID" =~ ^[0-9]+$ ]]
          [[ "$MANIFEST_SHA" =~ ^[a-f0-9]{64}$ ]]
          gh api "repos/$GITHUB_REPOSITORY/actions/runs/$PREVIEW_RUN_ID" --jq '[.head_sha,.conclusion,.event,.path]|@tsv' > "$RUNNER_TEMP/cv-preview-run"
          IFS=$'\t' read -r sha conclusion event workflow_path < "$RUNNER_TEMP/cv-preview-run"
          [[ "$sha" == "$GITHUB_SHA" && "$conclusion" == success && "$event" == workflow_dispatch && "$workflow_path" == .github/workflows/cloudflare-static.yml ]]
          """#},
        {name:"Download previously reviewed preview asset bytes",if:"inputs.mode == 'production'",uses:"actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333",with:{name:"static-site-${{ github.sha }}",path:"dist","run-id":"${{ inputs.preview_run_id }}","github-token":"${{ github.token }}"}},
        {name:"Download preview manifest",if:"inputs.mode == 'production'",uses:"actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333",with:{name:"static-site-manifest-${{ github.sha }}",path:".","run-id":"${{ inputs.preview_run_id }}","github-token":"${{ github.token }}"}},
        {name:"Verify exact reviewed manifest and static bytes",if:"inputs.mode == 'production'",env:{PREVIEW_RUN_ID:"${{ inputs.preview_run_id }}",MANIFEST_SHA:"${{ inputs.preview_manifest_sha256 }}"},run:#"""
          set -euo pipefail
          printf '%s  cv-manifest.json\n' "$MANIFEST_SHA" | sha256sum --check
          PYTHONPATH="$RUNNER_TEMP/cv-hash" mise exec -- python scripts/cloudflare-static.py verify dist cv-manifest.json "$GITHUB_SHA" "$PREVIEW_RUN_ID"
          """#},
        {name:"Upload checked static artifact",uses:"actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9",with:{name:"static-site-${{ github.sha }}",path:"dist","retention-days":7,"if-no-files-found":"error"}},
        {name:"Upload manifest and record its digest",uses:"actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9",with:{name:"static-site-manifest-${{ github.sha }}",path:"cv-manifest.json","retention-days":7,"if-no-files-found":"error"}},
        {name:"Record manifest SHA-256",run:"sha256sum cv-manifest.json >> \"$GITHUB_STEP_SUMMARY\""},
      ]
    }
    deploy: {
      if:"github.ref == 'refs/heads/main' && github.event_name == 'workflow_dispatch'"
      needs:["build"]
      uses:"pyrlyn/ci/.github/workflows/cloudflare-static.yml@cc00b38f204943e2aaff146b58edff2a9ddea223"
      permissions:{actions:"read"}
      with:{worker_name:"${{ vars.CLOUDFLARE_WORKER_NAME }}",account_id:"${{ vars.CLOUDFLARE_ACCOUNT_ID }}",mode:"${{ inputs.mode }}"}
      secrets:{cloudflare_api_token:"${{ secrets.CLOUDFLARE_STATIC_API_TOKEN }}"}
    }
  }
}
