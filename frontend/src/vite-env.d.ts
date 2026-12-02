/// <reference types="vite/client" />

interface ImportMetaEnv {
  /** Base URL of the FoundIt API (the Lambda Function URL), e.g. https://xxxx.lambda-url.us-east-1.on.aws */
  readonly VITE_API_URL?: string
}

interface ImportMeta {
  readonly env: ImportMetaEnv
}
